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

// Function name classification bitmask (computed once per module in `mir_optimize`)
const FNK_ALLOC: i64      = 1
const FNK_DROP_BUF: i64   = 2
const FNK_COLD_GROW: i64  = 4
const FNK_VEC_GROW: i64   = 8
const FNK_STD_PREFIX: i64 = 16
const FNK_MAIN: i64       = 32

// Cheap per-function opcode summary bitmask for skipping irrelevant passes
const FS_ALLOCA: i64      = 1
const FS_MEM: i64         = 2
const FS_FLOAT: i64       = 4
const FS_FDIV_SQRT: i64   = 8
const FS_VLOAD_F64X4: i64 = 16
const FS_SDIV: i64        = 32
const FS_REM: i64         = 64
const FS_MUL: i64         = 128
const FS_COND_BR: i64     = 256
const FS_CALL: i64        = 512
const FS_VEC_GROW: i64    = 1024
const FS_STORE_IDX: i64   = 2048
const FS_FMA_CAND: i64    = 4096
const FS_SELECT_CMP: i64  = 8192
const FS_NON_LEAF: i64    = 16384

fn build_fn_kind(m: MirMod) -> Vec[i64] {
    let n_fns = m.fn_names.len()
    var kind = Vec[i64].zeroed(n_fns)
    var fid: i64 = 0
    while fid < n_fns {
        let nm = m.fn_names.get(fid)
        var k: i64 = 0
        if str.ends_with(nm, "grace_alloc") || str.ends_with(nm, "grace_calloc") ||
           str.ends_with(nm, "rt_alloc_large")
        {
            k = k | FNK_ALLOC
        }
        if str.ends_with(nm, "grace_bytes_drop_buf") {
            k = k | FNK_DROP_BUF
        }
        if str.ends_with(nm, "grace_vec_grow") {
            k = k | FNK_VEC_GROW | FNK_COLD_GROW
        } else if str.ends_with(nm, "grace_bytes_grow") {
            k = k | FNK_COLD_GROW
        }
        if str.starts_with(nm, "gm_std_") {
            k = k | FNK_STD_PREFIX
        }
        if str.eq(nm, "main") {
            k = k | FNK_MAIN
        }
        kind[fid] = k
        fid += 1
    }
    kind
}

// Reusable module-wide scratch buffers for scalar/CFG/GVN/SCCP/dom/alloca_fwd passes.
// Allocated ONCE per `mir_optimize` invocation so per-function passes do zero heap churn.
struct OptCtx {
    pub fn_kind: Vec[i64],
    pub op_mask: Bytes,
    pub opt_flags: Bytes,
    pub ro_d0: Bytes,
    pub ro_d1: Bytes,
    pub ro_d2: Bytes,

    // GVN persistent self-unwinding hash buckets (always all -1 between functions)
    pub gvn_buckets: Vec[i64],
    pub gvn_ent_op: Vec[i64],
    pub gvn_ent_sub: Vec[i64],
    pub gvn_ent_ty: Vec[i64],
    pub gvn_ent_a: Vec[i64],
    pub gvn_ent_b: Vec[i64],
    pub gvn_ent_c: Vec[i64],
    pub gvn_ent_imm: Vec[i64],
    pub gvn_ent_vreg: Vec[i64],
    pub gvn_ent_bucket: Vec[i64],
    pub gvn_ent_prev: Vec[i64],
    pub gvn_dfs_node: Vec[i64],
    pub gvn_dfs_ch: Vec[i64],
    pub gvn_dfs_mark: Vec[i64],
    pub gvn_dfs_entered: Vec[i64],

    // dom_simplify persistent self-unwinding scoped hash buckets (always all -1 between functions)
    pub dom_cmp_buckets: Vec[i64],
    pub dom_bool_buckets: Vec[i64],
    pub dom_f_rpo: Vec[i64],
    pub dom_f_cc: Vec[i64],
    pub dom_f_a: Vec[i64],
    pub dom_f_b: Vec[i64],
    pub dom_f_next: Vec[i64],
    pub dom_node_head: Vec[i64],
    pub dom_cmp_fi: Vec[i64],
    pub dom_cmp_bkt: Vec[i64],
    pub dom_cmp_prev: Vec[i64],
    pub dom_bool_fi: Vec[i64],
    pub dom_bool_bkt: Vec[i64],
    pub dom_bool_prev: Vec[i64],
    pub dom_sdiv_sx: Vec[i64],
    pub dom_sdiv_mask: Vec[i64],
    pub dom_dfs_node: Vec[i64],
    pub dom_dfs_ch: Vec[i64],
    pub dom_dfs_m_cmp: Vec[i64],
    pub dom_dfs_m_bool: Vec[i64],
    pub dom_dfs_m_sdiv: Vec[i64],
    pub dom_dfs_entered: Vec[i64],

    // SCCP reusable buffers
    pub sccp_l2v: Vec[i64],
    pub sccp_up_lv: Vec[i64],
    pub sccp_up_iid: Vec[i64],
    pub sccp_up_r: Vec[i64],
    pub sccp_use_cnt: Vec[i64],
    pub sccp_use_start: Vec[i64],
    pub sccp_use_cur: Vec[i64],
    pub sccp_use_iids: Vec[i64],
    pub sccp_use_rs: Vec[i64],
    pub sccp_lat_st: Vec[i64],
    pub sccp_lat_val: Vec[i64],
    pub sccp_bb_exec: Vec[i64],
    pub sccp_edge_exec: Vec[i64],
    pub sccp_cfg_wl: Vec[i64],
    pub sccp_ssa_wl: Vec[i64],
    pub sccp_res: Vec[i64],

    // alloca_fwd reusable buffers (epoch-stamped open-addressed table, zero HashMaps!)
    pub af_need_out: Vec[i64],
    pub af_out_keys: Vec[i64],
    pub af_out_vals: Vec[i64],
    pub af_out_st: Vec[i64],
    pub af_out_ln: Vec[i64],
    pub af_slot_keys: Vec[i64],
    pub af_slot_vals: Vec[i64],
    pub af_slot_pos: Vec[i64],
    pub af_ht_ep: Vec[i64],
    pub af_ht_idx: Vec[i64],
    pub af_ht_epoch: i64,
    pub af_st_disp: Vec[i64],
    pub af_st_mw: Vec[i64],
    pub af_st_val: Vec[i64],
    pub af_st_rpo: Vec[i64],
    pub af_st_next: Vec[i64],
    pub af_clob_base: Vec[i64],
    pub af_clob_rpo: Vec[i64],

    // LICM reusable buffers
    pub licm_hdrs: Vec[i64],
    pub licm_work: Vec[i64],
    pub licm_blocks: Vec[i64],
    pub licm_hoist: Vec[i64],
}

impl OptCtx {
    pub fn __drop(mut self) {
        let _fn_kind = mir_take_vec(take self.fn_kind)
        let _op_mask = opt_take_bytes(take self.op_mask)
        let _opt_flags = opt_take_bytes(take self.opt_flags)
        let _ro_d0 = opt_take_bytes(take self.ro_d0)
        let _ro_d1 = opt_take_bytes(take self.ro_d1)
        let _ro_d2 = opt_take_bytes(take self.ro_d2)
        let _gvn_buckets = mir_take_vec(take self.gvn_buckets)
        let _gvn_ent_op = mir_take_vec(take self.gvn_ent_op)
        let _gvn_ent_sub = mir_take_vec(take self.gvn_ent_sub)
        let _gvn_ent_ty = mir_take_vec(take self.gvn_ent_ty)
        let _gvn_ent_a = mir_take_vec(take self.gvn_ent_a)
        let _gvn_ent_b = mir_take_vec(take self.gvn_ent_b)
        let _gvn_ent_c = mir_take_vec(take self.gvn_ent_c)
        let _gvn_ent_imm = mir_take_vec(take self.gvn_ent_imm)
        let _gvn_ent_vreg = mir_take_vec(take self.gvn_ent_vreg)
        let _gvn_ent_bucket = mir_take_vec(take self.gvn_ent_bucket)
        let _gvn_ent_prev = mir_take_vec(take self.gvn_ent_prev)
        let _gvn_dfs_node = mir_take_vec(take self.gvn_dfs_node)
        let _gvn_dfs_ch = mir_take_vec(take self.gvn_dfs_ch)
        let _gvn_dfs_mark = mir_take_vec(take self.gvn_dfs_mark)
        let _gvn_dfs_entered = mir_take_vec(take self.gvn_dfs_entered)
        let _dom_cmp_buckets = mir_take_vec(take self.dom_cmp_buckets)
        let _dom_bool_buckets = mir_take_vec(take self.dom_bool_buckets)
        let _dom_f_rpo = mir_take_vec(take self.dom_f_rpo)
        let _dom_f_cc = mir_take_vec(take self.dom_f_cc)
        let _dom_f_a = mir_take_vec(take self.dom_f_a)
        let _dom_f_b = mir_take_vec(take self.dom_f_b)
        let _dom_f_next = mir_take_vec(take self.dom_f_next)
        let _dom_node_head = mir_take_vec(take self.dom_node_head)
        let _dom_cmp_fi = mir_take_vec(take self.dom_cmp_fi)
        let _dom_cmp_bkt = mir_take_vec(take self.dom_cmp_bkt)
        let _dom_cmp_prev = mir_take_vec(take self.dom_cmp_prev)
        let _dom_bool_fi = mir_take_vec(take self.dom_bool_fi)
        let _dom_bool_bkt = mir_take_vec(take self.dom_bool_bkt)
        let _dom_bool_prev = mir_take_vec(take self.dom_bool_prev)
        let _dom_sdiv_sx = mir_take_vec(take self.dom_sdiv_sx)
        let _dom_sdiv_mask = mir_take_vec(take self.dom_sdiv_mask)
        let _dom_dfs_node = mir_take_vec(take self.dom_dfs_node)
        let _dom_dfs_ch = mir_take_vec(take self.dom_dfs_ch)
        let _dom_dfs_m_cmp = mir_take_vec(take self.dom_dfs_m_cmp)
        let _dom_dfs_m_bool = mir_take_vec(take self.dom_dfs_m_bool)
        let _dom_dfs_m_sdiv = mir_take_vec(take self.dom_dfs_m_sdiv)
        let _dom_dfs_entered = mir_take_vec(take self.dom_dfs_entered)
        let _sccp_l2v = mir_take_vec(take self.sccp_l2v)
        let _sccp_up_lv = mir_take_vec(take self.sccp_up_lv)
        let _sccp_up_iid = mir_take_vec(take self.sccp_up_iid)
        let _sccp_up_r = mir_take_vec(take self.sccp_up_r)
        let _sccp_use_cnt = mir_take_vec(take self.sccp_use_cnt)
        let _sccp_use_start = mir_take_vec(take self.sccp_use_start)
        let _sccp_use_cur = mir_take_vec(take self.sccp_use_cur)
        let _sccp_use_iids = mir_take_vec(take self.sccp_use_iids)
        let _sccp_use_rs = mir_take_vec(take self.sccp_use_rs)
        let _sccp_lat_st = mir_take_vec(take self.sccp_lat_st)
        let _sccp_lat_val = mir_take_vec(take self.sccp_lat_val)
        let _sccp_bb_exec = mir_take_vec(take self.sccp_bb_exec)
        let _sccp_edge_exec = mir_take_vec(take self.sccp_edge_exec)
        let _sccp_cfg_wl = mir_take_vec(take self.sccp_cfg_wl)
        let _sccp_ssa_wl = mir_take_vec(take self.sccp_ssa_wl)
        let _sccp_res = mir_take_vec(take self.sccp_res)
        let _af_need_out = mir_take_vec(take self.af_need_out)
        let _af_out_keys = mir_take_vec(take self.af_out_keys)
        let _af_out_vals = mir_take_vec(take self.af_out_vals)
        let _af_out_st = mir_take_vec(take self.af_out_st)
        let _af_out_ln = mir_take_vec(take self.af_out_ln)
        let _af_slot_keys = mir_take_vec(take self.af_slot_keys)
        let _af_slot_vals = mir_take_vec(take self.af_slot_vals)
        let _af_slot_pos = mir_take_vec(take self.af_slot_pos)
        let _af_ht_ep = mir_take_vec(take self.af_ht_ep)
        let _af_ht_idx = mir_take_vec(take self.af_ht_idx)
        let _af_st_disp = mir_take_vec(take self.af_st_disp)
        let _af_st_mw = mir_take_vec(take self.af_st_mw)
        let _af_st_val = mir_take_vec(take self.af_st_val)
        let _af_st_rpo = mir_take_vec(take self.af_st_rpo)
        let _af_st_next = mir_take_vec(take self.af_st_next)
        let _af_clob_base = mir_take_vec(take self.af_clob_base)
        let _af_clob_rpo = mir_take_vec(take self.af_clob_rpo)
        let _licm_hdrs = mir_take_vec(take self.licm_hdrs)
        let _licm_work = mir_take_vec(take self.licm_work)
        let _licm_blocks = mir_take_vec(take self.licm_blocks)
        let _licm_hoist = mir_take_vec(take self.licm_hoist)
    }
}

fn opt_take_bytes(take b: Bytes) -> Bytes { b }

fn vec_make_neg1(n: i64) -> Vec[i64] {
    var v = Vec[i64].with_capacity(n)
    var i: i64 = 0
    while i < n {
        v.push(-1)
        i += 1
    }
    v
}

@inline
fn opt_vec_ensure(mut v: Vec[i64], n: i64) {
    while v.len() < n {
        v.push(0)
    }
}

@inline
fn opt_vec_fill(mut v: Vec[i64], n: i64, val: i64) {
    while v.len() < n {
        v.push(val)
    }
    var i: i64 = 0
    while i < n {
        v[i] = val
        i += 1
    }
}

fn build_opt_flags_table() -> Bytes {
    var tbl = Bytes.zeroed(256)
    var op: i64 = 0
    while op < 256 {
        var f: i64 = 0
        if licm_is_pure_hoistable(op) { f = f | 1 }
        if licm_writes_memory(op) { f = f | 2 }
        if licm_may_trap_or_exit(op) { f = f | 4 }
        if op == MOP_CONST_I64 || op == MOP_CONST_F64 || op == MOP_LOAD || op == MOP_VLOAD ||
           op == MOP_LOAD_IDX || op == MOP_CALL || op == MOP_CALL_EXT || op == MOP_CALL_IND ||
           op == MOP_ALLOCA || op == MOP_ARG || op == MOP_CONST_STR || op == MOP_CONST_GLOBAL ||
           op == MOP_CONST_FN || op == MOP_THREAD_PTR || op == MOP_SYSCALL || op == MOP_BLACK_BOX
        {
            f = f | 8
        }
        if gvn_is_eligible(op) { f = f | 16 }
        if gvn_is_commutative(op) { f = f | 32 }
        tbl[op] = f
        op += 1
    }
    tbl
}

fn opt_ctx_new(m: MirMod, gvn_bkt_init: i64, dom_bkt_init: i64) -> OptCtx {
    let n_fns = m.fn_names.len()
    OptCtx {
        fn_kind: build_fn_kind(m),
        op_mask: mir_op_mask_table(),
        opt_flags: build_opt_flags_table(),
        ro_d0: Bytes.zeroed(n_fns),
        ro_d1: Bytes.zeroed(n_fns),
        ro_d2: Bytes.zeroed(n_fns),

        gvn_buckets: vec_make_neg1(gvn_bkt_init),
        gvn_ent_op: Vec[i64].with_capacity(128),
        gvn_ent_sub: Vec[i64].with_capacity(128),
        gvn_ent_ty: Vec[i64].with_capacity(128),
        gvn_ent_a: Vec[i64].with_capacity(128),
        gvn_ent_b: Vec[i64].with_capacity(128),
        gvn_ent_c: Vec[i64].with_capacity(128),
        gvn_ent_imm: Vec[i64].with_capacity(128),
        gvn_ent_vreg: Vec[i64].with_capacity(128),
        gvn_ent_bucket: Vec[i64].with_capacity(128),
        gvn_ent_prev: Vec[i64].with_capacity(128),
        gvn_dfs_node: Vec[i64].with_capacity(64),
        gvn_dfs_ch: Vec[i64].with_capacity(64),
        gvn_dfs_mark: Vec[i64].with_capacity(64),
        gvn_dfs_entered: Vec[i64].with_capacity(64),

        dom_cmp_buckets: vec_make_neg1(dom_bkt_init),
        dom_bool_buckets: vec_make_neg1(dom_bkt_init / 2),
        dom_f_rpo: Vec[i64].with_capacity(64),
        dom_f_cc: Vec[i64].with_capacity(64),
        dom_f_a: Vec[i64].with_capacity(64),
        dom_f_b: Vec[i64].with_capacity(64),
        dom_f_next: Vec[i64].with_capacity(64),
        dom_node_head: Vec[i64].with_capacity(64),
        dom_cmp_fi: Vec[i64].with_capacity(64),
        dom_cmp_bkt: Vec[i64].with_capacity(64),
        dom_cmp_prev: Vec[i64].with_capacity(64),
        dom_bool_fi: Vec[i64].with_capacity(32),
        dom_bool_bkt: Vec[i64].with_capacity(32),
        dom_bool_prev: Vec[i64].with_capacity(32),
        dom_sdiv_sx: Vec[i64].with_capacity(16),
        dom_sdiv_mask: Vec[i64].with_capacity(16),
        dom_dfs_node: Vec[i64].with_capacity(64),
        dom_dfs_ch: Vec[i64].with_capacity(64),
        dom_dfs_m_cmp: Vec[i64].with_capacity(64),
        dom_dfs_m_bool: Vec[i64].with_capacity(64),
        dom_dfs_m_sdiv: Vec[i64].with_capacity(64),
        dom_dfs_entered: Vec[i64].with_capacity(64),

        sccp_l2v: Vec[i64].with_capacity(128),
        sccp_up_lv: Vec[i64].with_capacity(256),
        sccp_up_iid: Vec[i64].with_capacity(256),
        sccp_up_r: Vec[i64].with_capacity(256),
        sccp_use_cnt: Vec[i64].with_capacity(128),
        sccp_use_start: Vec[i64].with_capacity(128),
        sccp_use_cur: Vec[i64].with_capacity(128),
        sccp_use_iids: Vec[i64].with_capacity(256),
        sccp_use_rs: Vec[i64].with_capacity(256),
        sccp_lat_st: Vec[i64].with_capacity(128),
        sccp_lat_val: Vec[i64].with_capacity(128),
        sccp_bb_exec: Vec[i64].with_capacity(64),
        sccp_edge_exec: Vec[i64].with_capacity(128),
        sccp_cfg_wl: Vec[i64].with_capacity(128),
        sccp_ssa_wl: Vec[i64].with_capacity(256),
        sccp_res: Vec[i64].zeroed(2),

        af_need_out: Vec[i64].with_capacity(64),
        af_out_keys: Vec[i64].with_capacity(64),
        af_out_vals: Vec[i64].with_capacity(64),
        af_out_st: Vec[i64].with_capacity(64),
        af_out_ln: Vec[i64].with_capacity(64),
        af_slot_keys: Vec[i64].with_capacity(32),
        af_slot_vals: Vec[i64].with_capacity(32),
        af_slot_pos: Vec[i64].with_capacity(32),
        af_ht_ep: Vec[i64].zeroed(128),
        af_ht_idx: Vec[i64].zeroed(128),
        af_ht_epoch: 1,
        af_st_disp: Vec[i64].with_capacity(32),
        af_st_mw: Vec[i64].with_capacity(32),
        af_st_val: Vec[i64].with_capacity(32),
        af_st_rpo: Vec[i64].with_capacity(32),
        af_st_next: Vec[i64].with_capacity(32),
        af_clob_base: Vec[i64].with_capacity(8),
        af_clob_rpo: Vec[i64].with_capacity(8),

        licm_hdrs: Vec[i64].with_capacity(16),
        licm_work: Vec[i64].with_capacity(32),
        licm_blocks: Vec[i64].with_capacity(32),
        licm_hoist: Vec[i64].with_capacity(32),
    }
}

fn af_ht_rebuild(mut ctx: OptCtx) {
    let n = ctx.af_slot_keys.len()
    while ctx.af_ht_ep.len() <= n * 2 {
        let old = ctx.af_ht_ep.len()
        var i: i64 = 0
        while i < old {
            ctx.af_ht_ep.push(0)
            ctx.af_ht_idx.push(0)
            i += 1
        }
    }
    ctx.af_ht_epoch += 1
    let ep = ctx.af_ht_epoch
    let mask = ctx.af_ht_ep.len() - 1
    var i: i64 = 0
    while i < n {
        let key = ctx.af_slot_keys[i]
        var h = key ^ (key >> 16) ^ (key >> 7)
        h = h ^ (h >> 11) ^ (h << 5)
        var slot = h & mask
        while ctx.af_ht_ep[slot] == ep { slot = (slot + 1) & mask }
        ctx.af_ht_ep[slot] = ep
        ctx.af_ht_idx[slot] = i
        i += 1
    }
}

@inline
fn af_slot_find(ctx: OptCtx, key: i64) -> i64 {
    let ep = ctx.af_ht_epoch
    let mask = ctx.af_ht_ep.len() - 1
    var h = key ^ (key >> 16) ^ (key >> 7)
    h = h ^ (h >> 11) ^ (h << 5)
    var slot = h & mask
    while ctx.af_ht_ep[slot] == ep {
        let idx = ctx.af_ht_idx[slot]
        if ctx.af_slot_keys[idx] == key { return idx }
        slot = (slot + 1) & mask
    }
    -1
}

@inline
fn af_slot_set(mut ctx: OptCtx, key: i64, val: i64, pos: i64) {
    let ep = ctx.af_ht_epoch
    var mask = ctx.af_ht_ep.len() - 1
    var h = key ^ (key >> 16) ^ (key >> 7)
    h = h ^ (h >> 11) ^ (h << 5)
    var slot = h & mask
    while ctx.af_ht_ep[slot] == ep {
        let idx = ctx.af_ht_idx[slot]
        if ctx.af_slot_keys[idx] == key {
            ctx.af_slot_vals[idx] = val
            if pos >= 0 { ctx.af_slot_pos[idx] = pos }
            return
        }
        slot = (slot + 1) & mask
    }
    let idx = ctx.af_slot_keys.len()
    ctx.af_slot_keys.push(key)
    ctx.af_slot_vals.push(val)
    ctx.af_slot_pos.push(if pos >= 0 { pos } else { 0 })
    if (idx + 1) * 2 >= ctx.af_ht_ep.len() {
        af_ht_rebuild(mut ctx)
        return
    }
    ctx.af_ht_ep[slot] = ep
    ctx.af_ht_idx[slot] = idx
}

fn opt_ctx_reset_ro(mut ctx: OptCtx) {
    let n = ctx.ro_d0.len()
    var i: i64 = 0
    while i < n {
        ctx.ro_d0[i] = 0
        ctx.ro_d1[i] = 0
        ctx.ro_d2[i] = 0
        i += 1
    }
}

@hot
fn fn_scan_summary(m: MirMod, fid: i64, fn_kind: Vec[i64]) -> i64 {
    var fs: i64 = 0
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                if op == MOP_ALLOCA {
                    fs = fs | FS_ALLOCA
                } else if op == MOP_LOAD || op == MOP_STORE {
                    fs = fs | FS_MEM
                } else if op == MOP_STORE_IDX {
                    fs = fs | FS_STORE_IDX
                } else if op == MOP_MUL {
                    fs = fs | FS_MUL
                } else if op == MOP_SDIV {
                    fs = fs | FS_SDIV
                } else if op == MOP_SREM || op == MOP_UREM {
                    fs = fs | FS_REM
                } else if op == MOP_BR {
                    fs = fs | FS_COND_BR
                } else if op == MOP_BR_ICMP {
                    fs = fs | FS_COND_BR | FS_SELECT_CMP
                } else if op == MOP_ICMP || op == MOP_SELECT {
                    fs = fs | FS_SELECT_CMP
                } else if op == MOP_CALL {
                    fs = fs | FS_CALL | FS_NON_LEAF
                    let tgt = m.in_imm[iid]
                    if tgt >= 0 && tgt < fn_kind.len() && (fn_kind[tgt] & FNK_VEC_GROW) != 0 {
                        fs = fs | FS_VEC_GROW
                    }
                } else if op == MOP_CALL_IND || op == MOP_CALL_EXT || op == MOP_SYSCALL ||
                          op == MOP_FIBER_SWAP
                {
                    fs = fs | FS_CALL | FS_NON_LEAF
                } else if op == MOP_TAILCALL || op == MOP_TAILCALL_IND {
                    fs = fs | FS_CALL
                } else if op >= MOP_FADD && op <= MOP_F32_TO_F16 {
                    fs = fs | FS_FLOAT
                    if op == MOP_FADD { fs = fs | FS_FMA_CAND }
                    else if op == MOP_FDIV || op == MOP_FSQRT { fs = fs | FS_FDIV_SQRT }
                } else if op == MOP_CONST_F64 {
                    fs = fs | FS_FLOAT
                } else if op == MOP_VLOAD && m.in_sub[iid] == VSUB_F64X4 {
                    fs = fs | FS_VLOAD_F64X4 | FS_FLOAT
                } else if op == MOP_VADD && m.in_sub[iid] >= VSUB_F32X4 {
                    fs = fs | FS_FMA_CAND | FS_FLOAT
                }
                iid = m.in_next[iid]
            }
        }
        bb = m.bb_fn_next[bb]
    }
    fs
}

/// Removes functions unreachable from `main`, `grace_rt_init`, and `MF_EXPORT`
/// roots (only active on full programs that define both `main` and `grace_rt_init`).
fn opt_prune_dead_fns(mut m: MirMod) -> i64 {
    let main_fid = mir_find_fn(m, "main")
    let init_fid = mir_find_fn(m, "grace_rt_init")
    if main_fid < 0 || init_fid < 0 { return 0 }
    if m.fn_entry_bb[main_fid] < 0 || m.fn_entry_bb[init_fid] < 0 { return 0 }

    let n_fns = m.fn_names.len()
    var reach = Bytes.zeroed(n_fns)
    var wl = Vec[i64].with_capacity(64)

    reach[main_fid] = 1
    wl.push(main_fid)
    if reach[init_fid] == 0 {
        reach[init_fid] = 1
        wl.push(init_fid)
    }
    var fid: i64 = 0
    while fid < n_fns {
        if m.fn_entry_bb[fid] >= 0 && (m.fn_flags[fid] & MF_EXPORT) != 0 && reach[fid] == 0 {
            reach[fid] = 1
            wl.push(fid)
        }
        fid += 1
    }

    while wl.len() > 0 {
        let cur = wl.pop()
        var bb = m.fn_bb_first[cur]
        while bb >= 0 {
            if m.bb_dead[bb] == 0 {
                var iid = m.bb_first[bb]
                while iid >= 0 {
                    let op = m.in_op[iid]
                    if op == MOP_CALL || op == MOP_TAILCALL || op == MOP_CONST_FN {
                        let tgt = m.in_imm[iid]
                        if tgt >= 0 && tgt < n_fns && reach[tgt] == 0 && m.fn_entry_bb[tgt] >= 0 {
                            reach[tgt] = 1
                            wl.push(tgt)
                        }
                    }
                    iid = m.in_next[iid]
                }
            }
            bb = m.bb_fn_next[bb]
        }
    }

    var pruned: i64 = 0
    fid = 0
    while fid < n_fns {
        if m.fn_entry_bb[fid] >= 0 && reach[fid] == 0 {
            var bb = m.fn_bb_first[fid]
            while bb >= 0 {
                let nxt = m.bb_fn_next[bb]
                if m.bb_dead[bb] == 0 {
                    mir_mark_bb_dead(mut m, bb)
                }
                bb = nxt
            }
            m.fn_entry_bb[fid] = -1
            m.fn_bb_first[fid] = -1
            m.fn_bb_last[fid] = -1
            m.fn_bb_count[fid] = 0
            pruned += 1
        }
        fid += 1
    }
    pruned
}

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

fn mir_prune_phi_edges_fcfg(mut m: MirMod, fcfg: MirFastCfg, mut sc: MirScratch) -> i64 {
    var pruned: i64 = 0
    let n = fcfg.n_rpo
    opt_vec_fill(mut sc.tmp1, n, 0)
    var r: i64 = 0
    while r < n {
        let bb = fcfg.rpo[r]
        let ps = fcfg.pred_start[r]
        let pl = fcfg.pred_len[r]
        var iid = m.bb_first[bb]
        while iid >= 0 && m.in_op[iid] == MOP_PHI {
            let st = m.in_aux_start[iid]
            let ln = m.in_aux_len[iid]
            let stamp = iid + 1
            var pi: i64 = 0
            while pi < pl {
                sc.tmp1[fcfg.preds[ps + pi]] = stamp
                pi += 1
            }
            var w: i64 = 0
            var k: i64 = 0
            while k < ln {
                let pbb = m.aux_a[st + k]
                let pr = fcfg_bb_rpo(fcfg, sc, pbb)
                if pr >= 0 && sc.tmp1[pr] == stamp {
                    sc.tmp1[pr] = 0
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

fn mir_prune_dead_phi_edges_fcfg(mut m: MirMod, fid: i64, mut fcfg: MirFastCfg, mut sc: MirScratch) -> i64 {
    mir_fcfg_invalidate(mut fcfg)
    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
    mir_prune_phi_edges_fcfg(mut m, fcfg, mut sc)
}

@inline
fn uf_find(mut sc: MirScratch, ep: i64, v0: i64) -> i64 {
    if v0 < 0 || v0 >= sc.vr_epoch.len() || sc.vr_epoch[v0] != ep {
        return v0
    }
    var v = v0
    while v >= 0 && v < sc.vr_epoch.len() && sc.vr_epoch[v] == ep {
        let nxt = sc.vr_val[v]
        if nxt < 0 || nxt == v { break }
        v = nxt
    }
    if v != v0 {
        var cur = v0
        while cur != v && cur >= 0 && cur < sc.vr_epoch.len() && sc.vr_epoch[cur] == ep {
            let nxt = sc.vr_val[cur]
            sc.vr_val[cur] = v
            if nxt < 0 || nxt == cur { break }
            cur = nxt
        }
    }
    v
}

fn uf_merge(mut sc: MirScratch, ep: i64, old_v: i64, new_v: i64) {
    if old_v < 0 || new_v < 0 || old_v == new_v { return }
    let r_old = uf_find(mut sc, ep, old_v)
    let r_new = uf_find(mut sc, ep, new_v)
    if r_old != r_new && r_old >= 0 && r_old < sc.vr_epoch.len() {
        sc.vr_epoch[r_old] = ep
        sc.vr_val[r_old] = r_new
    }
}

fn mir_apply_uf(mut m: MirMod, fid: i64, mut sc: MirScratch, ep: i64) {
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                let mask = mir_op_vreg_mask(op)
                if (mask & 1) != 0 && m.in_a[iid] >= 0 {
                    m.in_a[iid] = uf_find(mut sc, ep, m.in_a[iid])
                }
                if (mask & 2) != 0 && m.in_b[iid] >= 0 {
                    m.in_b[iid] = uf_find(mut sc, ep, m.in_b[iid])
                }
                if (mask & 4) != 0 && m.in_c[iid] >= 0 {
                    m.in_c[iid] = uf_find(mut sc, ep, m.in_c[iid])
                }
                if (mask & 8) != 0 {
                    let st = m.in_aux_start[iid]
                    let ln = m.in_aux_len[iid]
                    var k: i64 = 0
                    if op == MOP_PHI {
                        while k < ln {
                            if m.aux_b[st + k] >= 0 {
                                m.aux_b[st + k] = uf_find(mut sc, ep, m.aux_b[st + k])
                            }
                            k += 1
                        }
                    } else {
                        while k < ln {
                            if m.aux_a[st + k] >= 0 {
                                m.aux_a[st + k] = uf_find(mut sc, ep, m.aux_a[st + k])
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
@inline
fn mir_is_const_i64(m: MirMod, v: i64) -> bool {
    if v < 0 || v >= m.vreg_def.len() { return false }
    let d = m.vreg_def[v]
    d >= 0 && m.in_dead[d] == 0 && m.in_op[d] == MOP_CONST_I64
}

@inline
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
    var sc = mir_scratch_new(0, m.vreg_ty.len())
    opt_copy_prop_fast(mut m, fid, mut sc)
}

@hot
fn opt_copy_prop_fast(mut m: MirMod, fid: i64, mut sc: MirScratch) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var total_elim: i64 = 0

    var round: i64 = 0
    while round < 32 {
        round += 1
        var round_elim: i64 = 0
        let ep = mir_scratch_next_vr(mut sc, m.vreg_ty.len())

        var bb = m.fn_bb_first[fid]
        while bb >= 0 {
            if m.bb_dead[bb] == 0 {
                var iid = m.bb_first[bb]
                while iid >= 0 {
                    let nxt = m.in_next[iid]
                    let op = m.in_op[iid]
                    if op == MOP_COPY {
                        let dst = m.in_dst[iid]
                        let src = uf_find(mut sc, ep, m.in_a[iid])
                        if dst >= 0 && src >= 0 && dst != src &&
                           types_copy_compat(m.vreg_ty[dst], m.vreg_ty[src])
                        {
                            uf_merge(mut sc, ep, dst, src)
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
                                let v = uf_find(mut sc, ep, m.aux_b[st + k])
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
                                uf_merge(mut sc, ep, dst, uniq)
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
        mir_apply_uf(mut m, fid, mut sc, ep)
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

@inline
fn sccp_v2l_get(msc: MirScratch, v2l_ep: i64, v: i64) -> i64 {
    if v >= 0 && v < msc.vr_epoch.len() && msc.vr_epoch[v] == v2l_ep {
        return msc.vr_val[v]
    }
    -1
}

@inline
fn sccp_vreg_id(mut msc: MirScratch, v2l_ep: i64, mut l2v: Vec[i64], v: i64) -> i64 {
    if msc.vr_epoch[v] == v2l_ep { return msc.vr_val[v] }
    let idx = l2v.len()
    msc.vr_epoch[v] = v2l_ep
    msc.vr_val[v] = idx
    l2v.push(v)
    idx
}

fn sccp_find_edge(fcfg: MirFastCfg, from_r: i64, to_r: i64) -> i64 {
    let ss = fcfg.succ_start[from_r]
    let sl = fcfg.succ_len[from_r]
    var k: i64 = 0
    while k < sl {
        if fcfg.succs[ss + k] == to_r {
            return ss + k
        }
        k += 1
    }
    -1
}

fn sccp_mark_edge(fcfg: MirFastCfg, from_r: i64, to_r: i64, mut ctx: OptCtx) {
    let e = sccp_find_edge(fcfg, from_r, to_r)
    if e >= 0 && ctx.sccp_edge_exec[e] == 0 {
        ctx.sccp_edge_exec[e] = 1
        ctx.sccp_cfg_wl.push(e)
    }
}

@inline
fn sccp_lat_merge(lv: i64, new_st: i64, new_val: i64, mut ctx: OptCtx) {
    if lv < 0 || new_st == LAT_TOP { return }
    let cur_st = ctx.sccp_lat_st[lv]
    if cur_st == LAT_OVERDEF { return }
    if cur_st == LAT_TOP {
        ctx.sccp_lat_st[lv] = new_st
        ctx.sccp_lat_val[lv] = new_val
        ctx.sccp_ssa_wl.push(lv)
        return
    }
    if new_st == cur_st && new_val == ctx.sccp_lat_val[lv] {
        return
    }
    ctx.sccp_lat_st[lv] = LAT_OVERDEF
    ctx.sccp_ssa_wl.push(lv)
}

// Evaluates `MOP_ICMP` / `MOP_BR_ICMP` condition in the SCCP lattice.
// Writes result `(out_st, out_val)` into `ctx.sccp_res[0..1]`.
fn sccp_eval_icmp(
    m: MirMod,
    msc: MirScratch,
    v2l_ep: i64,
    cc: i64,
    a: i64,
    b: i64,
    mut ctx: OptCtx
) {
    if a < 0 || b < 0 {
        ctx.sccp_res[0] = LAT_OVERDEF
        ctx.sccp_res[1] = 0
        return
    }
    let op_ty = m.vreg_ty[a]
    if op_ty != MT_I64 && op_ty != MT_PTR && op_ty != MT_BOOL {
        ctx.sccp_res[0] = LAT_OVERDEF
        ctx.sccp_res[1] = 0
        return
    }
    let la = sccp_v2l_get(msc, v2l_ep, a)
    let lb = sccp_v2l_get(msc, v2l_ep, b)
    let sa = if la >= 0 { ctx.sccp_lat_st[la] } else { LAT_OVERDEF }
    let sb = if lb >= 0 { ctx.sccp_lat_st[lb] } else { LAT_OVERDEF }
    if a == b && sa != LAT_TOP {
        ctx.sccp_res[0] = LAT_CONST_I64
        ctx.sccp_res[1] = eval_icmp_same(cc)
        return
    }
    if sa == LAT_TOP || sb == LAT_TOP {
        ctx.sccp_res[0] = LAT_TOP
        ctx.sccp_res[1] = 0
        return
    }
    if sa == LAT_CONST_I64 && sb == LAT_CONST_I64 {
        ctx.sccp_res[0] = LAT_CONST_I64
        ctx.sccp_res[1] = eval_icmp_const(cc, ctx.sccp_lat_val[la], ctx.sccp_lat_val[lb])
        return
    }
    ctx.sccp_res[0] = LAT_OVERDEF
    ctx.sccp_res[1] = 0
}

// Evaluates a single instruction in the SCCP lattice (single merge exit, inline v2l).
@hot
fn sccp_eval_inst(
    m: MirMod,
    fcfg: MirFastCfg,
    msc: MirScratch,
    v2l_ep: i64,
    r: i64,
    iid: i64,
    mut ctx: OptCtx
) {
    let op = m.in_op[iid]
    let dst = m.in_dst[iid]
    if dst < 0 { return }
    let nvr = msc.vr_epoch.len()
    let ldst = if dst < nvr && msc.vr_epoch[dst] == v2l_ep { msc.vr_val[dst] } else { -1 }
    if ldst < 0 || ctx.sccp_lat_st[ldst] == LAT_OVERDEF { return }
    let ty = m.in_ty[iid]

    var res_st: i64 = LAT_OVERDEF
    var res_val: i64 = 0

    if op == MOP_CONST_I64 {
        res_st = LAT_CONST_I64
        res_val = m.in_imm[iid]
    } else if op == MOP_CONST_F64 {
        res_st = LAT_CONST_F64
        res_val = m.in_imm[iid]
    } else if op == MOP_COPY {
        let a = m.in_a[iid]
        let la = if a >= 0 && a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
        if la >= 0 {
            res_st = ctx.sccp_lat_st[la]
            res_val = ctx.sccp_lat_val[la]
        }
    } else if op == MOP_PHI {
        let st = m.in_aux_start[iid]
        let ln = m.in_aux_len[iid]
        let rpo_ep = fcfg.rpo_epoch
        let nbb = msc.bb_epoch.len()
        var acc_st: i64 = LAT_TOP
        var acc_val: i64 = 0
        var k: i64 = 0
        while k < ln {
            let pbb = m.aux_a[st + k]
            let pr = if pbb >= 0 && pbb < nbb && msc.bb_epoch[pbb] == rpo_ep { msc.bb_rpo[pbb] } else { -1 }
            if pr >= 0 {
                let ss = fcfg.succ_start[pr]
                let sl = fcfg.succ_len[pr]
                var e: i64 = -1
                if sl > 0 && fcfg.succs[ss] == r { e = ss }
                else if sl > 1 && fcfg.succs[ss + 1] == r { e = ss + 1 }
                if e >= 0 && ctx.sccp_edge_exec[e] != 0 {
                    let av = m.aux_b[st + k]
                    let lv = if av >= 0 && av < nvr && msc.vr_epoch[av] == v2l_ep { msc.vr_val[av] } else { -1 }
                    let vst = if lv >= 0 { ctx.sccp_lat_st[lv] } else { LAT_OVERDEF }
                    if vst == LAT_OVERDEF {
                        acc_st = LAT_OVERDEF
                        break
                    } else if vst == LAT_CONST_I64 || vst == LAT_CONST_F64 {
                        let vval = ctx.sccp_lat_val[lv]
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
        res_st = acc_st
        res_val = acc_val
    } else if op == MOP_ICMP {
        sccp_eval_icmp(m, msc, v2l_ep, m.in_sub[iid], m.in_a[iid], m.in_b[iid], mut ctx)
        res_st = ctx.sccp_res[0]
        res_val = ctx.sccp_res[1]
    } else if op == MOP_SELECT {
        let a = m.in_a[iid]
        let b = m.in_b[iid]
        let c = m.in_c[iid]
        let lc = if a >= 0 && a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
        let lt = if b >= 0 && b < nvr && msc.vr_epoch[b] == v2l_ep { msc.vr_val[b] } else { -1 }
        let lf = if c >= 0 && c < nvr && msc.vr_epoch[c] == v2l_ep { msc.vr_val[c] } else { -1 }
        let sc = if lc >= 0 { ctx.sccp_lat_st[lc] } else { LAT_OVERDEF }
        if sc == LAT_TOP { return }
        if sc == LAT_CONST_I64 {
            let pick = if ctx.sccp_lat_val[lc] != 0 { lt } else { lf }
            if pick >= 0 {
                res_st = ctx.sccp_lat_st[pick]
                res_val = ctx.sccp_lat_val[pick]
            }
        } else {
            let st_t = if lt >= 0 { ctx.sccp_lat_st[lt] } else { LAT_OVERDEF }
            let st_f = if lf >= 0 { ctx.sccp_lat_st[lf] } else { LAT_OVERDEF }
            if (st_t == LAT_CONST_I64 || st_t == LAT_CONST_F64) &&
               st_t == st_f && ctx.sccp_lat_val[lt] == ctx.sccp_lat_val[lf]
            {
                res_st = st_t
                res_val = ctx.sccp_lat_val[lt]
            } else if st_t == LAT_TOP || st_f == LAT_TOP {
                if st_t != LAT_OVERDEF && st_f != LAT_OVERDEF { return }
            }
        }
    } else if op >= MOP_NEG && op <= MOP_BSWAP {
        let a = m.in_a[iid]
        let la = if a >= 0 && a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
        let sa = if la >= 0 { ctx.sccp_lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        let narrow_swap = op == MOP_BSWAP && (ty == MT_I16 || ty == MT_I32)
        if sa == LAT_CONST_I64 && (ty == MT_I64 || ty == MT_PTR || narrow_swap) {
            let va = ctx.sccp_lat_val[la]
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
            res_st = LAT_CONST_I64
            res_val = rval
        }
    } else if (op >= MOP_ADD && op <= MOP_ASHR) || op == MOP_ROTL || op == MOP_ROTR ||
              (op >= MOP_SADD_SAT && op <= MOP_SMUL_OVF)
    {
        if ty == MT_I64 || ty == MT_PTR || ty == MT_BOOL {
            let a = m.in_a[iid]
            let b = m.in_b[iid]
            let la = if a >= 0 && a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
            let lb = if b >= 0 && b < nvr && msc.vr_epoch[b] == v2l_ep { msc.vr_val[b] } else { -1 }
            let sa = if la >= 0 { ctx.sccp_lat_st[la] } else { LAT_OVERDEF }
            let sb = if lb >= 0 { ctx.sccp_lat_st[lb] } else { LAT_OVERDEF }

            if (op == MOP_MUL || op == MOP_AND) &&
               ((sa == LAT_CONST_I64 && ctx.sccp_lat_val[la] == 0) ||
                (sb == LAT_CONST_I64 && ctx.sccp_lat_val[lb] == 0))
            {
                res_st = LAT_CONST_I64
                res_val = 0
            } else if op == MOP_OR && (ty == MT_I64 || ty == MT_PTR) &&
                      ((sa == LAT_CONST_I64 && ctx.sccp_lat_val[la] == -1) ||
                       (sb == LAT_CONST_I64 && ctx.sccp_lat_val[lb] == -1))
            {
                res_st = LAT_CONST_I64
                res_val = -1
            } else if sa == LAT_TOP || sb == LAT_TOP {
                return
            } else if sa == LAT_CONST_I64 && sb == LAT_CONST_I64 {
                let va = ctx.sccp_lat_val[la]
                let vb = ctx.sccp_lat_val[lb]
                var ok = true
                var rval: i64 = 0
                if op == MOP_ADD { rval = bits.add_wrap(va, vb) }
                else if op == MOP_SUB { rval = bits.sub_wrap(va, vb) }
                else if op == MOP_MUL { rval = bits.mul_wrap(va, vb) }
                else if op == MOP_SDIV {
                    if vb == 0 || (va == INT64_MIN && vb == -1) || ty == MT_BOOL { ok = false }
                    else { rval = va / vb }
                } else if op == MOP_SREM {
                    if vb == 0 || (va == INT64_MIN && vb == -1) || ty == MT_BOOL { ok = false }
                    else { rval = va % vb }
                } else if op == MOP_UDIV {
                    if vb == 0 || ty == MT_BOOL { ok = false }
                    else { rval = bits.udiv(va, vb) }
                } else if op == MOP_UREM {
                    if vb == 0 || ty == MT_BOOL { ok = false }
                    else { rval = bits.urem(va, vb) }
                } else if op == MOP_MULHI_U {
                    if ty == MT_BOOL { ok = false }
                    else {
                        let uhi = bits.mul_u128_hi(va, vb)
                        if m.in_sub[iid] != 0 {
                            rval = bits.sub_wrap(bits.sub_wrap(uhi, vb & (va >> 63)), va & (vb >> 63))
                        } else {
                            rval = uhi
                        }
                    }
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
                if ok {
                    if ty == MT_BOOL { rval = rval & 1 }
                    res_st = LAT_CONST_I64
                    res_val = rval
                }
            }
        }
    } else if op == MOP_LEA && (ty == MT_I64 || ty == MT_PTR) {
        let a = m.in_a[iid]
        let la = if a >= 0 && a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
        let sa = if la >= 0 { ctx.sccp_lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        if sa == LAT_CONST_I64 {
            var res = bits.add_wrap(ctx.sccp_lat_val[la], m.in_imm[iid])
            let b = m.in_b[iid]
            if b >= 0 {
                let lb = if b < nvr && msc.vr_epoch[b] == v2l_ep { msc.vr_val[b] } else { -1 }
                let sb = if lb >= 0 { ctx.sccp_lat_st[lb] } else { LAT_OVERDEF }
                if sb == LAT_TOP { return }
                if sb == LAT_CONST_I64 {
                    res = bits.add_wrap(res, bits.mul_wrap(ctx.sccp_lat_val[lb], m.in_c[iid]))
                    res_st = LAT_CONST_I64
                    res_val = res
                }
            } else {
                res_st = LAT_CONST_I64
                res_val = res
            }
        }
    } else if (op >= MOP_FADD && op <= MOP_FDIV) || op == MOP_FMIN || op == MOP_FMAX {
        if ty == MT_F64 {
            let a = m.in_a[iid]
            let b = m.in_b[iid]
            let la = if a >= 0 && a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
            let lb = if b >= 0 && b < nvr && msc.vr_epoch[b] == v2l_ep { msc.vr_val[b] } else { -1 }
            let sa = if la >= 0 { ctx.sccp_lat_st[la] } else { LAT_OVERDEF }
            let sb = if lb >= 0 { ctx.sccp_lat_st[lb] } else { LAT_OVERDEF }
            if sa == LAT_TOP || sb == LAT_TOP { return }
            if sa == LAT_CONST_F64 && sb == LAT_CONST_F64 {
                let fa = math.f64_from_bits(ctx.sccp_lat_val[la])
                let fb = math.f64_from_bits(ctx.sccp_lat_val[lb])
                var rf: f64 = 0.0
                if op == MOP_FADD { rf = fa + fb }
                else if op == MOP_FSUB { rf = fa - fb }
                else if op == MOP_FMUL { rf = fa * fb }
                else if op == MOP_FDIV { rf = fa / fb }
                else if op == MOP_FMIN { rf = if fa < fb { fa } else { fb } }
                else if op == MOP_FMAX { rf = if fa > fb { fa } else { fb } }
                res_st = LAT_CONST_F64
                res_val = math.f64_to_bits(rf)
            }
        }
    } else if op == MOP_FNEG || op == MOP_FSQRT || op == MOP_FABS ||
              (op >= MOP_FFLOOR && op <= MOP_FTRUNC)
    {
        if ty == MT_F64 {
            let a = m.in_a[iid]
            let la = if a >= 0 && a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
            let sa = if la >= 0 { ctx.sccp_lat_st[la] } else { LAT_OVERDEF }
            if sa == LAT_TOP { return }
            if sa == LAT_CONST_F64 {
                let va = ctx.sccp_lat_val[la]
                var ok = true
                var rbits: i64 = va
                if op == MOP_FNEG { rbits = va ^ INT64_MIN }
                else if op == MOP_FABS { rbits = va & 0x7FFFFFFFFFFFFFFF }
                else if op == MOP_FSQRT { rbits = math.f64_to_bits(math.sqrt(math.f64_from_bits(va))) }
                else {
                    let fa = math.f64_from_bits(va)
                    if (va & 0x7FF0000000000000) == 0x7FF0000000000000 {
                        ok = false
                    } else {
                        var rounded = fa
                        if math.fabs(fa) < 4503599627370496.0 { rounded = (fa as i64) as f64 }
                        if op == MOP_FFLOOR { rounded = math.floor(fa) }
                        else if op == MOP_FCEIL { rounded = math.ceil(fa) }
                        else if op == MOP_FROUND {
                            let frac = math.fabs(fa - rounded)
                            if frac == 0.5 { ok = false }
                            else if frac > 0.5 {
                                rounded = if fa < 0.0 { rounded - 1.0 } else { rounded + 1.0 }
                            }
                        }
                        if ok {
                            rbits = math.f64_to_bits(rounded)
                            if rounded == 0.0 { rbits = va & INT64_MIN }
                        }
                    }
                }
                if ok {
                    res_st = LAT_CONST_F64
                    res_val = rbits
                }
            }
        }
    } else if op == MOP_FFMA && ty == MT_F64 {
        let a = m.in_a[iid]
        let b = m.in_b[iid]
        let c = m.in_c[iid]
        let la = if a >= 0 && a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
        let lb = if b >= 0 && b < nvr && msc.vr_epoch[b] == v2l_ep { msc.vr_val[b] } else { -1 }
        let lc = if c >= 0 && c < nvr && msc.vr_epoch[c] == v2l_ep { msc.vr_val[c] } else { -1 }
        let sa = if la >= 0 { ctx.sccp_lat_st[la] } else { LAT_OVERDEF }
        let sb = if lb >= 0 { ctx.sccp_lat_st[lb] } else { LAT_OVERDEF }
        let sc = if lc >= 0 { ctx.sccp_lat_st[lc] } else { LAT_OVERDEF }
        if sa == LAT_TOP || sb == LAT_TOP || sc == LAT_TOP { return }
        if sa == LAT_CONST_F64 && sb == LAT_CONST_F64 && sc == LAT_CONST_F64 {
            let rv = math.fma(math.f64_from_bits(ctx.sccp_lat_val[la]),
                              math.f64_from_bits(ctx.sccp_lat_val[lb]),
                              math.f64_from_bits(ctx.sccp_lat_val[lc]))
            res_st = LAT_CONST_F64
            res_val = math.f64_to_bits(rv)
        }
    } else if op == MOP_FCMP {
        let a = m.in_a[iid]
        if a >= 0 && m.vreg_ty[a] == MT_F64 {
            let b = m.in_b[iid]
            let la = if a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
            let lb = if b >= 0 && b < nvr && msc.vr_epoch[b] == v2l_ep { msc.vr_val[b] } else { -1 }
            let sa = if la >= 0 { ctx.sccp_lat_st[la] } else { LAT_OVERDEF }
            let sb = if lb >= 0 { ctx.sccp_lat_st[lb] } else { LAT_OVERDEF }
            if sa == LAT_TOP || sb == LAT_TOP { return }
            if sa == LAT_CONST_F64 && sb == LAT_CONST_F64 {
                res_st = LAT_CONST_I64
                res_val = eval_fcmp_const(m.in_sub[iid], ctx.sccp_lat_val[la], ctx.sccp_lat_val[lb])
            }
        }
    } else if op == MOP_I64_TO_F64 {
        let a = m.in_a[iid]
        let la = if a >= 0 && a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
        let sa = if la >= 0 { ctx.sccp_lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        if sa == LAT_CONST_I64 {
            res_st = LAT_CONST_F64
            res_val = math.f64_to_bits(ctx.sccp_lat_val[la] as f64)
        }
    } else if op == MOP_F64_TO_I64 {
        let a = m.in_a[iid]
        let la = if a >= 0 && a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
        let sa = if la >= 0 { ctx.sccp_lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        if sa == LAT_CONST_F64 {
            let fa = math.f64_from_bits(ctx.sccp_lat_val[la])
            if fa == fa && fa >= -9223372036854775808.0 && fa < 9223372036854775808.0 {
                res_st = LAT_CONST_I64
                res_val = fa as i64
            }
        }
    } else if op == MOP_F64_TO_BITS {
        let a = m.in_a[iid]
        let la = if a >= 0 && a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
        let sa = if la >= 0 { ctx.sccp_lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        if sa == LAT_CONST_F64 {
            res_st = LAT_CONST_I64
            res_val = ctx.sccp_lat_val[la]
        }
    } else if op == MOP_BITS_TO_F64 {
        let a = m.in_a[iid]
        let la = if a >= 0 && a < nvr && msc.vr_epoch[a] == v2l_ep { msc.vr_val[a] } else { -1 }
        let sa = if la >= 0 { ctx.sccp_lat_st[la] } else { LAT_OVERDEF }
        if sa == LAT_TOP { return }
        if sa == LAT_CONST_I64 {
            res_st = LAT_CONST_F64
            res_val = ctx.sccp_lat_val[la]
        }
    }

    // Single inline lattice merge at function exit
    if res_st == LAT_TOP { return }
    let old_st = ctx.sccp_lat_st[ldst]
    if old_st == LAT_TOP {
        ctx.sccp_lat_st[ldst] = res_st
        ctx.sccp_lat_val[ldst] = res_val
        ctx.sccp_ssa_wl.push(ldst)
    } else if old_st != res_st || (res_st != LAT_OVERDEF && ctx.sccp_lat_val[ldst] != res_val) {
        ctx.sccp_lat_st[ldst] = LAT_OVERDEF
        ctx.sccp_lat_val[ldst] = 0
        ctx.sccp_ssa_wl.push(ldst)
    }
}

fn sccp_visit_term(
    m: MirMod,
    fcfg: MirFastCfg,
    msc: MirScratch,
    v2l_ep: i64,
    r: i64,
    term: i64,
    mut ctx: OptCtx
) {
    let op = m.in_op[term]
    if op == MOP_JMP {
        let tgt = m.in_imm[term]
        if tgt >= 0 {
            let tr = fcfg_bb_rpo(fcfg, msc, tgt)
            if tr >= 0 { sccp_mark_edge(fcfg, r, tr, mut ctx) }
        }
        return
    }
    if op == MOP_BR {
        let tbb = m.in_b[term]
        let fbb = m.in_c[term]
        let tr = fcfg_bb_rpo(fcfg, msc, tbb)
        let fr = fcfg_bb_rpo(fcfg, msc, fbb)
        if tbb == fbb {
            if tr >= 0 { sccp_mark_edge(fcfg, r, tr, mut ctx) }
            return
        }
        let lc = sccp_v2l_get(msc, v2l_ep, m.in_a[term])
        let sc = if lc >= 0 { ctx.sccp_lat_st[lc] } else { LAT_OVERDEF }
        if sc == LAT_TOP { return }
        if sc == LAT_CONST_I64 {
            if ctx.sccp_lat_val[lc] != 0 {
                if tr >= 0 { sccp_mark_edge(fcfg, r, tr, mut ctx) }
            } else {
                if fr >= 0 { sccp_mark_edge(fcfg, r, fr, mut ctx) }
            }
            return
        }
        if tr >= 0 { sccp_mark_edge(fcfg, r, tr, mut ctx) }
        if fr >= 0 { sccp_mark_edge(fcfg, r, fr, mut ctx) }
        return
    }
    if op == MOP_BR_ICMP {
        let tbb = mir_unpack_true_bb(m.in_imm[term])
        let fbb = mir_unpack_false_bb(m.in_imm[term])
        let tr = fcfg_bb_rpo(fcfg, msc, tbb)
        let fr = fcfg_bb_rpo(fcfg, msc, fbb)
        if tbb == fbb {
            if tr >= 0 { sccp_mark_edge(fcfg, r, tr, mut ctx) }
            return
        }
        sccp_eval_icmp(m, msc, v2l_ep, m.in_sub[term], m.in_a[term], m.in_b[term], mut ctx)
        if ctx.sccp_res[0] == LAT_TOP { return }
        if ctx.sccp_res[0] == LAT_CONST_I64 {
            if ctx.sccp_res[1] != 0 {
                if tr >= 0 { sccp_mark_edge(fcfg, r, tr, mut ctx) }
            } else {
                if fr >= 0 { sccp_mark_edge(fcfg, r, fr, mut ctx) }
            }
            return
        }
        if tr >= 0 { sccp_mark_edge(fcfg, r, tr, mut ctx) }
        if fr >= 0 { sccp_mark_edge(fcfg, r, fr, mut ctx) }
    }
}

/// Wegman-Zadeck Sparse Conditional Constant Propagation & dead-branch folding.
/// Returns the number of folded instructions, branches, and dead blocks eliminated.
pub fn opt_sccp(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var sc = mir_scratch_new(m.bb_first.len(), m.vreg_ty.len())
    var fcfg = mir_fcfg_new()
    var ctx = opt_ctx_new(m, 64, 64)
    opt_sccp_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
}

@hot
fn opt_sccp_fast(mut m: MirMod, fid: i64, mut fcfg: MirFastCfg, mut msc: MirScratch, mut ctx: OptCtx) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut msc)
    let n_rpo = fcfg.n_rpo
    if n_rpo == 0 { return 0 }

    let v2l_ep = mir_scratch_next_vr(mut msc, m.vreg_ty.len())

    // Fast path for DAG CFGs (no retreating edges, ~75% of all functions!):
    // RPO is a topological order of both CFG and SSA def-use, so Wegman-Zadeck SCCP
    // converges in ONE forward sweep with ZERO CSR def-use graph and ZERO worklists!
    if !fcfg.has_retreating {
        ctx.sccp_lat_st.clear()
        ctx.sccp_lat_val.clear()
        opt_vec_fill(mut ctx.sccp_bb_exec, n_rpo, 0)
        opt_vec_fill(mut ctx.sccp_edge_exec, fcfg.n_edges, 0)
        ctx.sccp_bb_exec[0] = 1
        var changes: i64 = 0
        var cfg_changed = false
        let rpo_ep = fcfg.rpo_epoch
        let nbb = msc.bb_epoch.len()
        let nvr = msc.vr_epoch.len()

        var r: i64 = 0
        while r < n_rpo {
            if ctx.sccp_bb_exec[r] != 0 {
                let bb = fcfg.rpo[r]
                let ss = fcfg.succ_start[r]
                let sl = fcfg.succ_len[r]
                var first_non_phi: i64 = -1
                var iid = m.bb_first[bb]
                while iid >= 0 {
                    let nxt = m.in_next[iid]
                    let op = m.in_op[iid]
                    if op >= MOP_JMP && op <= MOP_UNREACHABLE {
                        if op == MOP_JMP {
                            let tgt = m.in_imm[iid]
                            let tr = if tgt >= 0 && tgt < nbb && msc.bb_epoch[tgt] == rpo_ep { msc.bb_rpo[tgt] } else { -1 }
                            if tr >= 0 {
                                if sl > 0 && fcfg.succs[ss] == tr { ctx.sccp_edge_exec[ss] = 1 }
                                else if sl > 1 && fcfg.succs[ss + 1] == tr { ctx.sccp_edge_exec[ss + 1] = 1 }
                                ctx.sccp_bb_exec[tr] = 1
                            }
                        } else if op == MOP_BR {
                            let tbb = m.in_b[iid]
                            let fbb = m.in_c[iid]
                            let tr = if tbb >= 0 && tbb < nbb && msc.bb_epoch[tbb] == rpo_ep { msc.bb_rpo[tbb] } else { -1 }
                            let fr = if fbb >= 0 && fbb < nbb && msc.bb_epoch[fbb] == rpo_ep { msc.bb_rpo[fbb] } else { -1 }
                            if tbb == fbb {
                                mir_set_term_jmp(mut m, iid, tbb)
                                changes += 1
                                cfg_changed = true
                                if tr >= 0 {
                                    if sl > 0 && fcfg.succs[ss] == tr { ctx.sccp_edge_exec[ss] = 1 }
                                    else if sl > 1 && fcfg.succs[ss + 1] == tr { ctx.sccp_edge_exec[ss + 1] = 1 }
                                    ctx.sccp_bb_exec[tr] = 1
                                }
                            } else {
                                let ca = m.in_a[iid]
                                let lc = if ca >= 0 && ca < nvr && msc.vr_epoch[ca] == v2l_ep { msc.vr_val[ca] } else { -1 }
                                if lc >= 0 && ctx.sccp_lat_st[lc] == LAT_CONST_I64 {
                                    let taken_t = ctx.sccp_lat_val[lc] != 0
                                    let tgt = if taken_t { tbb } else { fbb }
                                    let tgt_r = if taken_t { tr } else { fr }
                                    mir_set_term_jmp(mut m, iid, tgt)
                                    changes += 1
                                    cfg_changed = true
                                    if tgt_r >= 0 {
                                        if sl > 0 && fcfg.succs[ss] == tgt_r { ctx.sccp_edge_exec[ss] = 1 }
                                        else if sl > 1 && fcfg.succs[ss + 1] == tgt_r { ctx.sccp_edge_exec[ss + 1] = 1 }
                                        ctx.sccp_bb_exec[tgt_r] = 1
                                    }
                                } else {
                                    if tr >= 0 {
                                        if sl > 0 && fcfg.succs[ss] == tr { ctx.sccp_edge_exec[ss] = 1 }
                                        else if sl > 1 && fcfg.succs[ss + 1] == tr { ctx.sccp_edge_exec[ss + 1] = 1 }
                                        ctx.sccp_bb_exec[tr] = 1
                                    }
                                    if fr >= 0 {
                                        if sl > 0 && fcfg.succs[ss] == fr { ctx.sccp_edge_exec[ss] = 1 }
                                        else if sl > 1 && fcfg.succs[ss + 1] == fr { ctx.sccp_edge_exec[ss + 1] = 1 }
                                        ctx.sccp_bb_exec[fr] = 1
                                    }
                                }
                            }
                        } else if op == MOP_BR_ICMP {
                            let imm = m.in_imm[iid]
                            let tbb = (imm >> 32) & 0xFFFFFFFF
                            let fbb = imm & 0xFFFFFFFF
                            let tr = if tbb >= 0 && tbb < nbb && msc.bb_epoch[tbb] == rpo_ep { msc.bb_rpo[tbb] } else { -1 }
                            let fr = if fbb >= 0 && fbb < nbb && msc.bb_epoch[fbb] == rpo_ep { msc.bb_rpo[fbb] } else { -1 }
                            if tbb == fbb {
                                mir_set_term_jmp(mut m, iid, tbb)
                                changes += 1
                                cfg_changed = true
                                if tr >= 0 {
                                    if sl > 0 && fcfg.succs[ss] == tr { ctx.sccp_edge_exec[ss] = 1 }
                                    else if sl > 1 && fcfg.succs[ss + 1] == tr { ctx.sccp_edge_exec[ss + 1] = 1 }
                                    ctx.sccp_bb_exec[tr] = 1
                                }
                            } else {
                                sccp_eval_icmp(m, msc, v2l_ep, m.in_sub[iid], m.in_a[iid], m.in_b[iid], mut ctx)
                                if ctx.sccp_res[0] == LAT_CONST_I64 {
                                    let taken_t = ctx.sccp_res[1] != 0
                                    let tgt = if taken_t { tbb } else { fbb }
                                    let tgt_r = if taken_t { tr } else { fr }
                                    mir_set_term_jmp(mut m, iid, tgt)
                                    changes += 1
                                    cfg_changed = true
                                    if tgt_r >= 0 {
                                        if sl > 0 && fcfg.succs[ss] == tgt_r { ctx.sccp_edge_exec[ss] = 1 }
                                        else if sl > 1 && fcfg.succs[ss + 1] == tgt_r { ctx.sccp_edge_exec[ss + 1] = 1 }
                                        ctx.sccp_bb_exec[tgt_r] = 1
                                    }
                                } else {
                                    if tr >= 0 {
                                        if sl > 0 && fcfg.succs[ss] == tr { ctx.sccp_edge_exec[ss] = 1 }
                                        else if sl > 1 && fcfg.succs[ss + 1] == tr { ctx.sccp_edge_exec[ss + 1] = 1 }
                                        ctx.sccp_bb_exec[tr] = 1
                                    }
                                    if fr >= 0 {
                                        if sl > 0 && fcfg.succs[ss] == fr { ctx.sccp_edge_exec[ss] = 1 }
                                        else if sl > 1 && fcfg.succs[ss + 1] == fr { ctx.sccp_edge_exec[ss + 1] = 1 }
                                        ctx.sccp_bb_exec[fr] = 1
                                    }
                                }
                            }
                        }
                    } else {
                        let dst = m.in_dst[iid]
                        if dst >= 0 && msc.vr_epoch[dst] != v2l_ep {
                            let ldst = ctx.sccp_lat_st.len()
                            msc.vr_epoch[dst] = v2l_ep
                            msc.vr_val[dst] = ldst
                            if op == MOP_CONST_I64 {
                                ctx.sccp_lat_st.push(LAT_CONST_I64)
                                ctx.sccp_lat_val.push(m.in_imm[iid])
                            } else if op == MOP_CONST_F64 {
                                ctx.sccp_lat_st.push(LAT_CONST_F64)
                                ctx.sccp_lat_val.push(m.in_imm[iid])
                            } else if op == MOP_LOAD || op == MOP_CALL || op == MOP_CALL_EXT ||
                                      op == MOP_CALL_IND || op == MOP_ARG || op == MOP_ALLOCA ||
                                      op == MOP_CONST_STR || op == MOP_CONST_GLOBAL || op == MOP_CONST_FN ||
                                      op == MOP_LOAD_IDX || op == MOP_VLOAD || op == MOP_SYSCALL ||
                                      op == MOP_THREAD_PTR || op == MOP_BLACK_BOX
                            {
                                ctx.sccp_lat_st.push(LAT_OVERDEF)
                                ctx.sccp_lat_val.push(0)
                            } else if op == MOP_COPY {
                                let ca = m.in_a[iid]
                                let la = if ca >= 0 && ca < nvr && msc.vr_epoch[ca] == v2l_ep { msc.vr_val[ca] } else { -1 }
                                if la >= 0 {
                                    let cst = ctx.sccp_lat_st[la]
                                    let cval = ctx.sccp_lat_val[la]
                                    ctx.sccp_lat_st.push(cst)
                                    ctx.sccp_lat_val.push(cval)
                                    if cst == LAT_CONST_I64 || cst == LAT_CONST_F64 {
                                        m.in_op[iid] = if cst == LAT_CONST_I64 { MOP_CONST_I64 } else { MOP_CONST_F64 }
                                        m.in_sub[iid] = 0
                                        m.in_a[iid] = -1
                                        m.in_b[iid] = -1
                                        m.in_c[iid] = -1
                                        m.in_imm[iid] = cval
                                        m.in_aux_len[iid] = 0
                                        changes += 1
                                    }
                                } else {
                                    ctx.sccp_lat_st.push(LAT_OVERDEF)
                                    ctx.sccp_lat_val.push(0)
                                }
                            } else {
                                ctx.sccp_lat_st.push(LAT_TOP)
                                ctx.sccp_lat_val.push(0)
                                sccp_eval_inst(m, fcfg, msc, v2l_ep, r, iid, mut ctx)
                                let st = ctx.sccp_lat_st[ldst]
                                if st == LAT_CONST_I64 || st == LAT_CONST_F64 {
                                    if op == MOP_PHI && first_non_phi < 0 {
                                        first_non_phi = mir_first_non_phi(m, bb)
                                    }
                                    let new_op = if st == LAT_CONST_I64 { MOP_CONST_I64 } else { MOP_CONST_F64 }
                                    m.in_op[iid] = new_op
                                    m.in_sub[iid] = 0
                                    m.in_a[iid] = -1
                                    m.in_b[iid] = -1
                                    m.in_c[iid] = -1
                                    m.in_imm[iid] = ctx.sccp_lat_val[ldst]
                                    m.in_aux_len[iid] = 0
                                    if op == MOP_PHI && first_non_phi >= 0 {
                                        mir_move_inst_before(mut m, iid, first_non_phi)
                                    }
                                    changes += 1
                                }
                            }
                        }
                    }
                    iid = nxt
                }
                ctx.sccp_ssa_wl.clear()
            }
            r += 1
        }

        if n_rpo > 1 || cfg_changed {
            let entry = m.fn_entry_bb[fid]
            var cur_bb = m.fn_bb_first[fid]
            while cur_bb >= 0 {
                if m.bb_dead[cur_bb] == 0 && cur_bb != entry {
                    let cr = if cur_bb < nbb && msc.bb_epoch[cur_bb] == rpo_ep { msc.bb_rpo[cur_bb] } else { -1 }
                    if cr < 0 || ctx.sccp_bb_exec[cr] == 0 {
                        mir_mark_bb_dead(mut m, cur_bb)
                        changes += 1
                        cfg_changed = true
                    }
                }
                cur_bb = m.bb_fn_next[cur_bb]
            }

            if cfg_changed {
                let _ = mir_prune_dead_phi_edges_fcfg(mut m, fid, mut fcfg, mut msc)
            }
        }
        return changes
    }

    // General cyclic CFG path: filtered Wegman-Zadeck worklist SCCP
    // Pre-settles CONST/LOAD/CALL/ARG/ALLOCA vregs and omits settled/non-foldable edges from CSR!
    ctx.sccp_l2v.clear()
    ctx.sccp_up_lv.clear()
    ctx.sccp_up_iid.clear()
    ctx.sccp_up_r.clear()
    let nv_def = m.vreg_def.len()

    var r: i64 = 0
    while r < n_rpo {
        let bb = fcfg.rpo[r]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            let dst = m.in_dst[iid]
            if dst >= 0 {
                let _ = sccp_vreg_id(mut msc, v2l_ep, mut ctx.sccp_l2v, dst)
            }
            let op = m.in_op[iid]
            if op == MOP_BR || op == MOP_BR_ICMP || (dst >= 0 && (ctx.opt_flags[op] & 8) == 0) {
                let mask = ctx.op_mask[op]
                if (mask & 1) != 0 {
                    let va = m.in_a[iid]
                    if va >= 0 && va < nv_def {
                        let d = m.vreg_def[va]
                        if d >= 0 && (ctx.opt_flags[m.in_op[d]] & 8) == 0 {
                            let lv = sccp_vreg_id(mut msc, v2l_ep, mut ctx.sccp_l2v, va)
                            ctx.sccp_up_lv.push(lv); ctx.sccp_up_iid.push(iid); ctx.sccp_up_r.push(r)
                        }
                    }
                }
                if (mask & 2) != 0 {
                    let vb = m.in_b[iid]
                    if vb >= 0 && vb < nv_def {
                        let d = m.vreg_def[vb]
                        if d >= 0 && (ctx.opt_flags[m.in_op[d]] & 8) == 0 {
                            let lv = sccp_vreg_id(mut msc, v2l_ep, mut ctx.sccp_l2v, vb)
                            ctx.sccp_up_lv.push(lv); ctx.sccp_up_iid.push(iid); ctx.sccp_up_r.push(r)
                        }
                    }
                }
                if (mask & 4) != 0 {
                    let vc = m.in_c[iid]
                    if vc >= 0 && vc < nv_def {
                        let d = m.vreg_def[vc]
                        if d >= 0 && (ctx.opt_flags[m.in_op[d]] & 8) == 0 {
                            let lv = sccp_vreg_id(mut msc, v2l_ep, mut ctx.sccp_l2v, vc)
                            ctx.sccp_up_lv.push(lv); ctx.sccp_up_iid.push(iid); ctx.sccp_up_r.push(r)
                        }
                    }
                }
                if (mask & 8) != 0 && op == MOP_PHI {
                    let st = m.in_aux_start[iid]
                    let ln = m.in_aux_len[iid]
                    var k: i64 = 0
                    while k < ln {
                        let vv = m.aux_b[st + k]
                        if vv >= 0 && vv < nv_def {
                            let d = m.vreg_def[vv]
                            if d >= 0 && (ctx.opt_flags[m.in_op[d]] & 8) == 0 {
                                let lv = sccp_vreg_id(mut msc, v2l_ep, mut ctx.sccp_l2v, vv)
                                ctx.sccp_up_lv.push(lv); ctx.sccp_up_iid.push(iid); ctx.sccp_up_r.push(r)
                            }
                        }
                        k += 1
                    }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    let nv = ctx.sccp_l2v.len()
    let nu = ctx.sccp_up_lv.len()
    opt_vec_fill(mut ctx.sccp_use_cnt, nv, 0)
    var ui: i64 = 0
    while ui < nu {
        let lv = ctx.sccp_up_lv[ui]
        ctx.sccp_use_cnt[lv] = ctx.sccp_use_cnt[lv] + 1
        ui += 1
    }
    opt_vec_ensure(mut ctx.sccp_use_start, nv)
    var off: i64 = 0
    var lv_i: i64 = 0
    while lv_i < nv {
        ctx.sccp_use_start[lv_i] = off
        off += ctx.sccp_use_cnt[lv_i]
        lv_i += 1
    }
    opt_vec_fill(mut ctx.sccp_use_cur, nv, 0)
    opt_vec_ensure(mut ctx.sccp_use_iids, nu)
    opt_vec_ensure(mut ctx.sccp_use_rs, nu)
    ui = 0
    while ui < nu {
        let lv = ctx.sccp_up_lv[ui]
        let pos = ctx.sccp_use_start[lv] + ctx.sccp_use_cur[lv]
        ctx.sccp_use_iids[pos] = ctx.sccp_up_iid[ui]
        ctx.sccp_use_rs[pos] = ctx.sccp_up_r[ui]
        ctx.sccp_use_cur[lv] = ctx.sccp_use_cur[lv] + 1
        ui += 1
    }

    // 2. Initialize lattice (pre-settling immutable CONST & OVERDEF defs), executable blocks/edges, and worklists
    opt_vec_fill(mut ctx.sccp_lat_st, nv, 0)
    opt_vec_fill(mut ctx.sccp_lat_val, nv, 0)
    lv_i = 0
    while lv_i < nv {
        let v = ctx.sccp_l2v[lv_i]
        if v >= 0 && v < nv_def {
            let d = m.vreg_def[v]
            if d >= 0 && m.in_dead[d] == 0 {
                let dop = m.in_op[d]
                if dop == MOP_CONST_I64 {
                    ctx.sccp_lat_st[lv_i] = LAT_CONST_I64
                    ctx.sccp_lat_val[lv_i] = m.in_imm[d]
                } else if dop == MOP_CONST_F64 {
                    ctx.sccp_lat_st[lv_i] = LAT_CONST_F64
                    ctx.sccp_lat_val[lv_i] = m.in_imm[d]
                } else if (ctx.opt_flags[dop] & 8) != 0 {
                    ctx.sccp_lat_st[lv_i] = LAT_OVERDEF
                }
            }
        }
        lv_i += 1
    }
    opt_vec_fill(mut ctx.sccp_bb_exec, n_rpo, 0)
    opt_vec_fill(mut ctx.sccp_edge_exec, fcfg.n_edges, 0)
    ctx.sccp_cfg_wl.clear()
    ctx.sccp_ssa_wl.clear()

    // Seed entry block (r = 0)
    ctx.sccp_bb_exec[0] = 1
    var entry_iid = m.bb_first[fcfg.rpo[0]]
    while entry_iid >= 0 {
        let eop = m.in_op[entry_iid]
        if eop == MOP_JMP || eop == MOP_BR || eop == MOP_BR_ICMP {
            sccp_visit_term(m, fcfg, msc, v2l_ep, 0, entry_iid, mut ctx)
        } else if m.in_dst[entry_iid] >= 0 && (ctx.opt_flags[eop] & 8) == 0 {
            sccp_eval_inst(m, fcfg, msc, v2l_ep, 0, entry_iid, mut ctx)
        }
        entry_iid = m.in_next[entry_iid]
    }

    // 3. Worklist fixed-point propagation
    while ctx.sccp_cfg_wl.len() > 0 || ctx.sccp_ssa_wl.len() > 0 {
        while ctx.sccp_cfg_wl.len() > 0 {
            let e = ctx.sccp_cfg_wl.pop()
            let dst_r = fcfg.succs[e]
            let dst_bb = fcfg.rpo[dst_r]
            if ctx.sccp_bb_exec[dst_r] == 0 {
                ctx.sccp_bb_exec[dst_r] = 1
                var iid = m.bb_first[dst_bb]
                while iid >= 0 {
                    let iop = m.in_op[iid]
                    if iop == MOP_JMP || iop == MOP_BR || iop == MOP_BR_ICMP {
                        sccp_visit_term(m, fcfg, msc, v2l_ep, dst_r, iid, mut ctx)
                    } else if m.in_dst[iid] >= 0 && (ctx.opt_flags[iop] & 8) == 0 {
                        sccp_eval_inst(m, fcfg, msc, v2l_ep, dst_r, iid, mut ctx)
                    }
                    iid = m.in_next[iid]
                }
            } else {
                var iid = m.bb_first[dst_bb]
                while iid >= 0 && m.in_op[iid] == MOP_PHI {
                    sccp_eval_inst(m, fcfg, msc, v2l_ep, dst_r, iid, mut ctx)
                    iid = m.in_next[iid]
                }
            }
        }

        while ctx.sccp_ssa_wl.len() > 0 {
            let lv = ctx.sccp_ssa_wl.pop()
            let ust = ctx.sccp_use_start[lv]
            let uln = ctx.sccp_use_cnt[lv]
            var k: i64 = 0
            while k < uln {
                let ur = ctx.sccp_use_rs[ust + k]
                if ctx.sccp_bb_exec[ur] != 0 {
                    let uiid = ctx.sccp_use_iids[ust + k]
                    let uop = m.in_op[uiid]
                    if (ctx.op_mask[uop] & 32) != 0 {
                        sccp_visit_term(m, fcfg, msc, v2l_ep, ur, uiid, mut ctx)
                    } else {
                        sccp_eval_inst(m, fcfg, msc, v2l_ep, ur, uiid, mut ctx)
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
        if ctx.sccp_bb_exec[r] != 0 {
            let bb = fcfg.rpo[r]
            let first_non_phi = mir_first_non_phi(m, bb)
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let nxt = m.in_next[iid]
                let op = m.in_op[iid]
                let dst = m.in_dst[iid]
                if dst >= 0 && op != MOP_CONST_I64 && op != MOP_CONST_F64 {
                    let ldst = sccp_v2l_get(msc, v2l_ep, dst)
                    if ldst >= 0 {
                        let st = ctx.sccp_lat_st[ldst]
                        if st == LAT_CONST_I64 || st == LAT_CONST_F64 {
                            let new_op = if st == LAT_CONST_I64 { MOP_CONST_I64 } else { MOP_CONST_F64 }
                            m.in_op[iid] = new_op
                            m.in_sub[iid] = 0
                            m.in_a[iid] = -1
                            m.in_b[iid] = -1
                            m.in_c[iid] = -1
                            m.in_imm[iid] = ctx.sccp_lat_val[ldst]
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
                    let lc = sccp_v2l_get(msc, v2l_ep, m.in_a[term])
                    if lc >= 0 && ctx.sccp_lat_st[lc] == LAT_CONST_I64 {
                        let tgt = if ctx.sccp_lat_val[lc] != 0 { tbb } else { fbb }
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
                    sccp_eval_icmp(m, msc, v2l_ep, m.in_sub[term], m.in_a[term], m.in_b[term], mut ctx)
                    if ctx.sccp_res[0] == LAT_CONST_I64 {
                        let tgt = if ctx.sccp_res[1] != 0 { tbb } else { fbb }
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
            let cr = fcfg_bb_rpo(fcfg, msc, cur_bb)
            if cr < 0 || ctx.sccp_bb_exec[cr] == 0 {
                mir_mark_bb_dead(mut m, cur_bb)
                changes += 1
                cfg_changed = true
            }
        }
        cur_bb = m.bb_fn_next[cur_bb]
    }

    if cfg_changed {
        let _ = mir_prune_dead_phi_edges_fcfg(mut m, fid, mut fcfg, mut msc)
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
    var sc = mir_scratch_new(m.bb_first.len(), m.vreg_ty.len())
    var fcfg = mir_fcfg_new()
    opt_instcombine_fast(mut m, fid, mut fcfg, mut sc)
}

@hot
fn opt_instcombine_fast(mut m: MirMod, fid: i64, mut fcfg: MirFastCfg, mut sc: MirScratch) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var total_changes: i64 = 0
    var out_idx = Vec[i64].zeroed(1)

    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
    var round: i64 = 0
    while round < 24 {
        round += 1
        var round_changes: i64 = 0
        var made_copy = false
        var cfg_changed = false

        var ri: i64 = 0
        while ri < fcfg.n_rpo {
            let bb = fcfg.rpo[ri]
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
                            } else if m.in_dead[da] == 0 && m.in_op[da] == MOP_ADD && mir_is_const_i64(m, m.in_b[da]) {
                                // (x * c0 + c1) * c2 -> x * (c0 * c2) + (c1 * c2)
                                let add_a = m.in_a[da]
                                if add_a >= 0 && m.vreg_def[add_a] >= 0 {
                                    let dm = m.vreg_def[add_a]
                                    if m.in_dead[dm] == 0 && m.in_op[dm] == MOP_MUL && mir_is_const_i64(m, m.in_b[dm]) {
                                        let x = m.in_a[dm]
                                        let c0 = mir_const_i64_val(m, m.in_b[dm])
                                        let c1 = mir_const_i64_val(m, m.in_b[da])
                                        let nc0 = bits.mul_wrap(c0, cb)
                                        let nc1 = bits.mul_wrap(c1, cb)
                                        let cv0 = ic_emit_const_i64_before(mut m, iid, ty, nc0)
                                        let mv = mir_new_vreg(mut m, ty)
                                        let _ = mir_emit_before(mut m, iid, MOP_MUL, ty, 0, mv, x, cv0, -1, 0)
                                        let cv1 = ic_emit_const_i64_before(mut m, iid, ty, nc1)
                                        m.in_op[iid] = MOP_ADD
                                        m.in_a[iid] = mv
                                        m.in_b[iid] = cv1
                                        round_changes += 1
                                    }
                                } else {
                                    // (x + c1) * c2 -> x * c2 + (c1 * c2)
                                    let c1 = mir_const_i64_val(m, m.in_b[da])
                                    let nc1 = bits.mul_wrap(c1, cb)
                                    let cv0 = ic_emit_const_i64_before(mut m, iid, ty, cb)
                                    let mv = mir_new_vreg(mut m, ty)
                                    let _ = mir_emit_before(mut m, iid, MOP_MUL, ty, 0, mv, add_a, cv0, -1, 0)
                                    let cv1 = ic_emit_const_i64_before(mut m, iid, ty, nc1)
                                    m.in_op[iid] = MOP_ADD
                                    m.in_a[iid] = mv
                                    m.in_b[iid] = cv1
                                    round_changes += 1
                                }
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
                            } else if m.in_dead[da] == 0 && cb > 0 && (cb & bits.add_wrap(cb, 1)) == 0 {
                                // Low-bit mask M = 2^k - 1: strip redundant inner masks & reduce constants mod 2^k
                                let dop = m.in_op[da]
                                if dop == MOP_ADD || dop == MOP_SUB || dop == MOP_MUL {
                                    let la = m.in_a[da]
                                    let lb = m.in_b[da]
                                    var nla = la
                                    var nlb = lb
                                    var mod_changed = false
                                    if la >= 0 && m.vreg_def[la] >= 0 {
                                        let dla = m.vreg_def[la]
                                        if m.in_dead[dla] == 0 && m.in_op[dla] == MOP_AND && mir_is_const_i64(m, m.in_b[dla]) {
                                            if (mir_const_i64_val(m, m.in_b[dla]) & cb) == cb {
                                                nla = m.in_a[dla]
                                                mod_changed = true
                                            }
                                        } else if dop == MOP_ADD && m.in_dead[dla] == 0 && m.in_op[dla] == MOP_MUL && mir_is_const_i64(m, m.in_b[dla]) {
                                            let mla = m.in_a[dla]
                                            let mc = mir_const_i64_val(m, m.in_b[dla])
                                            var nmla = mla
                                            var nmc = mc
                                            var m_chg = false
                                            if mla >= 0 && m.vreg_def[mla] >= 0 {
                                                let dmla = m.vreg_def[mla]
                                                if m.in_dead[dmla] == 0 && m.in_op[dmla] == MOP_AND && mir_is_const_i64(m, m.in_b[dmla]) {
                                                    if (mir_const_i64_val(m, m.in_b[dmla]) & cb) == cb {
                                                        nmla = m.in_a[dmla]
                                                        m_chg = true
                                                    }
                                                }
                                            }
                                            if (mc & cb) != mc {
                                                nmc = mc & cb
                                                m_chg = true
                                            }
                                            if m_chg {
                                                let mcv = ic_emit_const_i64_before(mut m, iid, ty, nmc)
                                                let nmv = mir_new_vreg(mut m, ty)
                                                let _ = mir_emit_before(mut m, iid, MOP_MUL, ty, 0, nmv, nmla, mcv, -1, 0)
                                                nla = nmv
                                                mod_changed = true
                                            }
                                        }
                                    }
                                    if lb >= 0 && mir_is_const_i64(m, lb) {
                                        let cv_old = mir_const_i64_val(m, lb)
                                        if (cv_old & cb) != cv_old {
                                            nlb = ic_emit_const_i64_before(mut m, iid, ty, cv_old & cb)
                                            mod_changed = true
                                        }
                                    } else if lb >= 0 && m.vreg_def[lb] >= 0 {
                                        let dlb = m.vreg_def[lb]
                                        if m.in_dead[dlb] == 0 && m.in_op[dlb] == MOP_AND && mir_is_const_i64(m, m.in_b[dlb]) {
                                            if (mir_const_i64_val(m, m.in_b[dlb]) & cb) == cb {
                                                nlb = m.in_a[dlb]
                                                mod_changed = true
                                            }
                                        }
                                    }
                                    if mod_changed {
                                        let nv = mir_new_vreg(mut m, ty)
                                        let _ = mir_emit_before(mut m, iid, dop, ty, 0, nv, nla, nlb, -1, 0)
                                        m.in_a[iid] = nv
                                        round_changes += 1
                                    }
                                }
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
                        } else if m.in_dead[da] == 0 && m.in_op[da] == MOP_SREM &&
                                  (m.in_sub[iid] == CC_EQ || m.in_sub[iid] == CC_NE) &&
                                  mir_is_const_i64(m, m.in_b[da])
                        {
                            let dval = mir_const_i64_val(m, m.in_b[da])
                            if dval >= 2 && mir_is_pow2_u64(dval) {
                                // (x % 2^k) == 0 <-> (x & (2^k - 1)) == 0 (exact for all i64!)
                                let mv = ic_emit_const_i64_before(mut m, iid, MT_I64, dval - 1)
                                let av = mir_new_vreg(mut m, MT_I64)
                                let _ = mir_emit_before(mut m, iid, MOP_AND, MT_I64, 0, av, m.in_a[da], mv, -1, 0)
                                m.in_a[iid] = av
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
                    if mir_is_const_i64(m, b) {
                        let nd = bits.add_wrap(m.in_imm[iid], bits.mul_wrap(mir_const_i64_val(m, b), m.in_c[iid]))
                        if mir_is_disp32(nd) {
                            m.in_op[iid] = MOP_LOAD
                            m.in_b[iid] = -1
                            m.in_c[iid] = -1
                            m.in_imm[iid] = nd
                            round_changes += 1
                            iid = nxt
                            continue
                        }
                    }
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
                } else if op == MOP_STORE_IDX {
                    if mir_is_const_i64(m, b) {
                        let mw = mir_unpack_store_idx_mw(m.in_sub[iid])
                        let sc = mir_unpack_store_idx_scale(m.in_sub[iid])
                        let nd = bits.add_wrap(m.in_imm[iid], bits.mul_wrap(mir_const_i64_val(m, b), sc))
                        if mir_is_disp32(nd) {
                            m.in_op[iid] = MOP_STORE
                            m.in_sub[iid] = mw
                            m.in_b[iid] = m.in_c[iid]
                            m.in_c[iid] = -1
                            m.in_imm[iid] = nd
                            round_changes += 1
                            iid = nxt
                            continue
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
                    } else if (m.in_sub[iid] == CC_EQ || m.in_sub[iid] == CC_NE) &&
                              mir_is_const_i64(m, b) && mir_const_i64_val(m, b) == 0 &&
                              a >= 0 && m.vreg_def[a] >= 0
                    {
                        let da = m.vreg_def[a]
                        if m.in_dead[da] == 0 && m.in_op[da] == MOP_SREM && mir_is_const_i64(m, m.in_b[da]) {
                            let dval = mir_const_i64_val(m, m.in_b[da])
                            if dval >= 2 && mir_is_pow2_u64(dval) {
                                let mv = ic_emit_const_i64_before(mut m, iid, MT_I64, dval - 1)
                                let av = mir_new_vreg(mut m, MT_I64)
                                let _ = mir_emit_before(mut m, iid, MOP_AND, MT_I64, 0, av, m.in_a[da], mv, -1, 0)
                                m.in_a[iid] = av
                                round_changes += 1
                            }
                        }
                    }
                }

                iid = nxt
            }
            ri += 1
        }

        if made_copy {
            let _ = opt_copy_prop_fast(mut m, fid, mut sc)
        }
        if cfg_changed {
            let _ = mir_prune_dead_phi_edges_fcfg(mut m, fid, mut fcfg, mut sc)
        }
        total_changes += round_changes
        if round_changes == 0 { break }
    }

    total_changes
}

// ===========================================================================
// 6. Pass 5: Dominator-Scoped GVN / CSE (`opt_gvn`)
// ===========================================================================

@inline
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

@inline
fn gvn_is_commutative(op: i64) -> bool {
    op == MOP_ADD || op == MOP_MUL || op == MOP_MULHI_U ||
    op == MOP_AND || op == MOP_OR || op == MOP_XOR ||
    op == MOP_SADD_SAT || op == MOP_SADD_OVF || op == MOP_SMUL_OVF ||
    op == MOP_FADD || op == MOP_FMUL ||
    op == MOP_VADD || op == MOP_VMUL ||
    op == MOP_VAND || op == MOP_VOR || op == MOP_VXOR
}

@inline
fn gvn_hash(op: i64, sub: i64, ty: i64, a: i64, b: i64, c: i64, imm: i64) -> i64 {
    var h = (op << 20) ^ (sub << 14) ^ (ty << 9) ^ a ^ (b << 11) ^ (c << 23) ^ imm
    h = h ^ (h >> 17) ^ (h << 7)
    h = h ^ (h >> 11) ^ (h << 15)
    h ^ (h >> 27)
}

/// Dominator-tree scoped Global Value Numbering / Common Subexpression Elimination.
/// Deduplicates pure computations, constants, compares, and LEAs across dominating
/// blocks with commutative canonicalization and O(1) LIFO scope pop.
/// Returns the number of redundant instructions eliminated.
pub fn opt_gvn(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var sc = mir_scratch_new(m.bb_first.len(), m.vreg_ty.len())
    var fcfg = mir_fcfg_new()
    var ctx = opt_ctx_new(m, 128, 64)
    opt_gvn_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
}

@hot
fn opt_gvn_fast(mut m: MirMod, fid: i64, mut fcfg: MirFastCfg, mut sc: MirScratch, mut ctx: OptCtx) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    mir_fcfg_ensure(m, fid, CFG_DOMINATORS, mut fcfg, mut sc)
    let n_rpo = fcfg.n_rpo
    if n_rpo == 0 { return 0 }

    // Count instructions to ensure persistent bucket table has load factor <= 0.5
    var est_insts: i64 = 0
    var r: i64 = 0
    while r < n_rpo {
        var iid = m.bb_first[fcfg.rpo[r]]
        while iid >= 0 {
            est_insts += 1
            iid = m.in_next[iid]
        }
        r += 1
    }
    while ctx.gvn_buckets.len() < est_insts * 2 {
        let cur_len = ctx.gvn_buckets.len()
        var gi: i64 = 0
        while gi < cur_len {
            ctx.gvn_buckets.push(-1)
            gi += 1
        }
    }
    let bmask = ctx.gvn_buckets.len() - 1

    ctx.gvn_ent_op.clear()
    ctx.gvn_ent_sub.clear()
    ctx.gvn_ent_ty.clear()
    ctx.gvn_ent_a.clear()
    ctx.gvn_ent_b.clear()
    ctx.gvn_ent_c.clear()
    ctx.gvn_ent_imm.clear()
    ctx.gvn_ent_vreg.clear()
    ctx.gvn_ent_bucket.clear()
    ctx.gvn_ent_prev.clear()

    let uf_ep = mir_scratch_next_vr(mut sc, m.vreg_ty.len())
    var eliminated: i64 = 0

    ctx.gvn_dfs_node.clear()
    ctx.gvn_dfs_ch.clear()
    ctx.gvn_dfs_mark.clear()
    ctx.gvn_dfs_entered.clear()

    ctx.gvn_dfs_node.push(0)
    ctx.gvn_dfs_ch.push(0)
    ctx.gvn_dfs_mark.push(0)
    ctx.gvn_dfs_entered.push(0)

    while ctx.gvn_dfs_node.len() > 0 {
        let top = ctx.gvn_dfs_node.len() - 1
        let r_node = ctx.gvn_dfs_node[top]

        if ctx.gvn_dfs_entered[top] == 0 {
            ctx.gvn_dfs_entered[top] = 1
            ctx.gvn_dfs_mark[top] = ctx.gvn_ent_op.len()
            let bb = fcfg.rpo[r_node]

            var iid = m.bb_first[bb]
            while iid >= 0 {
                let nxt = m.in_next[iid]
                let op = m.in_op[iid]
                let mask = ctx.op_mask[op]

                if eliminated > 0 {
                    if (mask & 1) != 0 && m.in_a[iid] >= 0 {
                        m.in_a[iid] = uf_find(mut sc, uf_ep, m.in_a[iid])
                    }
                    if (mask & 2) != 0 && m.in_b[iid] >= 0 {
                        m.in_b[iid] = uf_find(mut sc, uf_ep, m.in_b[iid])
                    }
                    if (mask & 4) != 0 && m.in_c[iid] >= 0 {
                        m.in_c[iid] = uf_find(mut sc, uf_ep, m.in_c[iid])
                    }
                }

                let dst = m.in_dst[iid]
                let fl = ctx.opt_flags[op]
                if dst >= 0 && (fl & 16) != 0 {
                    var ksub = m.in_sub[iid]
                    let kty = m.in_ty[iid]
                    var ka = if (mask & 1) != 0 { m.in_a[iid] } else { -1 }
                    var kb = if (mask & 2) != 0 { m.in_b[iid] } else { -1 }
                    var kc = if (mask & 4) != 0 || op == MOP_LEA { m.in_c[iid] } else { -1 }
                    let kimm = m.in_imm[iid]

                    if (fl & 32) != 0 {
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

                    var gh = (op << 20) ^ (ksub << 14) ^ (kty << 9) ^ ka ^ (kb << 11) ^ (kc << 23) ^ kimm
                    gh = gh ^ (gh >> 17) ^ (gh << 7)
                    gh = gh ^ (gh >> 11) ^ (gh << 15)
                    let h = (gh ^ (gh >> 27)) & bmask
                    var found_v: i64 = -1
                    var cur = ctx.gvn_buckets[h]
                    while cur >= 0 {
                        if ctx.gvn_ent_op[cur] == op && ctx.gvn_ent_sub[cur] == ksub && ctx.gvn_ent_ty[cur] == kty &&
                           ctx.gvn_ent_a[cur] == ka && ctx.gvn_ent_b[cur] == kb && ctx.gvn_ent_c[cur] == kc &&
                           ctx.gvn_ent_imm[cur] == kimm
                        {
                            found_v = ctx.gvn_ent_vreg[cur]
                            break
                        }
                        cur = ctx.gvn_ent_prev[cur]
                    }

                    if found_v >= 0 {
                        uf_merge(mut sc, uf_ep, dst, found_v)
                        mir_remove_inst(mut m, iid)
                        eliminated += 1
                    } else {
                        let idx = ctx.gvn_ent_op.len()
                        ctx.gvn_ent_op.push(op)
                        ctx.gvn_ent_sub.push(ksub)
                        ctx.gvn_ent_ty.push(kty)
                        ctx.gvn_ent_a.push(ka)
                        ctx.gvn_ent_b.push(kb)
                        ctx.gvn_ent_c.push(kc)
                        ctx.gvn_ent_imm.push(kimm)
                        ctx.gvn_ent_vreg.push(dst)
                        ctx.gvn_ent_bucket.push(h)
                        ctx.gvn_ent_prev.push(ctx.gvn_buckets[h])
                        ctx.gvn_buckets[h] = idx
                    }
                }
                iid = nxt
            }
        }

        let ci = ctx.gvn_dfs_ch[top]
        if ci < fcfg.dom_len[r_node] {
            ctx.gvn_dfs_ch[top] = ci + 1
            let child_r = fcfg.dom_ch[fcfg.dom_start[r_node] + ci]
            ctx.gvn_dfs_node.push(child_r)
            ctx.gvn_dfs_ch.push(0)
            ctx.gvn_dfs_mark.push(0)
            ctx.gvn_dfs_entered.push(0)
        } else {
            let mark = ctx.gvn_dfs_mark[top]
            while ctx.gvn_ent_op.len() > mark {
                let idx = ctx.gvn_ent_op.len() - 1
                let h = ctx.gvn_ent_bucket[idx]
                ctx.gvn_buckets[h] = ctx.gvn_ent_prev[idx]
                let _ = ctx.gvn_ent_op.pop()
                let _ = ctx.gvn_ent_sub.pop()
                let _ = ctx.gvn_ent_ty.pop()
                let _ = ctx.gvn_ent_a.pop()
                let _ = ctx.gvn_ent_b.pop()
                let _ = ctx.gvn_ent_c.pop()
                let _ = ctx.gvn_ent_imm.pop()
                let _ = ctx.gvn_ent_vreg.pop()
                let _ = ctx.gvn_ent_bucket.pop()
                let _ = ctx.gvn_ent_prev.pop()
            }
            let _ = ctx.gvn_dfs_node.pop()
            let _ = ctx.gvn_dfs_ch.pop()
            let _ = ctx.gvn_dfs_mark.pop()
            let _ = ctx.gvn_dfs_entered.pop()
        }
    }

    if eliminated > 0 {
        mir_apply_uf(mut m, fid, mut sc, uf_ep)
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

fn is_vec_hdr_ptr(m: MirMod, v: i64) -> bool {
    if v < 0 || v >= m.vreg_def.len() { return false }
    let d = m.vreg_def[v]
    d >= 0 && m.in_dead[d] == 0 && (m.in_op[d] == MOP_ALLOCA || m.in_op[d] == MOP_ARG)
}

fn is_vec_elem_store_idx(m: MirMod, iid: i64) -> bool {
    let op = m.in_op[iid]
    if op != MOP_STORE_IDX && op != MOP_STORE { return false }
    let sb = m.in_a[iid]
    if sb < 0 || sb >= m.vreg_def.len() { return false }
    let dsb = m.vreg_def[sb]
    if dsb < 0 || m.in_dead[dsb] != 0 { return false }
    if m.in_op[dsb] == MOP_LOAD && m.in_imm[dsb] == 0 {
        return is_vec_hdr_ptr(m, m.in_a[dsb])
    }
    if m.in_op[dsb] == MOP_CALL {
        let tgt = m.in_imm[dsb]
        if tgt >= 0 && tgt < m.fn_names.len() {
            let nm = m.fn_names.get(tgt)
            if str.ends_with(nm, "grace_alloc") || str.ends_with(nm, "grace_calloc") ||
               str.ends_with(nm, "rt_alloc_large")
            {
                return true
            }
        }
    }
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
fn is_vec_elem_store_idx_fast(m: MirMod, iid: i64, fn_kind: Vec[i64]) -> bool {
    let op = m.in_op[iid]
    if op != MOP_STORE_IDX && op != MOP_STORE { return false }
    let sb = m.in_a[iid]
    if sb < 0 || sb >= m.vreg_def.len() { return false }
    let dsb = m.vreg_def[sb]
    if dsb < 0 || m.in_dead[dsb] != 0 { return false }
    if m.in_op[dsb] == MOP_LOAD && m.in_imm[dsb] == 0 {
        return is_vec_hdr_ptr(m, m.in_a[dsb])
    }
    if m.in_op[dsb] == MOP_CALL {
        let tgt = m.in_imm[dsb]
        if tgt >= 0 && tgt < fn_kind.len() && (fn_kind[tgt] & FNK_ALLOC) != 0 {
            return true
        }
    }
    false
}

fn slp_is_fresh_alloc_fast(m: MirMod, v: i64, fn_kind: Vec[i64]) -> bool {
    if v < 0 || v >= m.vreg_def.len() { return false }
    let d = m.vreg_def[v]
    if d < 0 || m.in_dead[d] != 0 { return false }
    let op = m.in_op[d]
    if op == MOP_ALLOCA { return true }
    if op == MOP_CALL {
        let tgt = m.in_imm[d]
        if tgt >= 0 && tgt < fn_kind.len() && (fn_kind[tgt] & FNK_ALLOC) != 0 {
            return true
        }
    }
    false
}

@inline
fn flicm_vreg_is_inv_ep(m: MirMod, fcfg: MirFastCfg, sc: MirScratch, h_rpo: i64, h_pre: i64, hoisted_ep: i64, v: i64) -> bool {
    if v < 0 { return true }
    if v >= m.vreg_def.len() { return false }
    if v < sc.vr_epoch.len() && sc.vr_epoch[v] == hoisted_ep { return true }
    let d = m.vreg_def[v]
    if d < 0 || m.in_dead[d] != 0 { return false }
    let def_bb = m.in_bb[d]
    if def_bb < 0 || def_bb >= sc.bb_epoch.len() || sc.bb_epoch[def_bb] != fcfg.rpo_epoch { return false }
    let def_r = sc.bb_rpo[def_bb]
    def_r != h_rpo && fcfg.dom_pre[def_r] <= h_pre && h_pre < fcfg.dom_end[def_r]
}

fn flicm_inst_operands_inv_ep(m: MirMod, op_mask: Bytes, fcfg: MirFastCfg, sc: MirScratch, h_rpo: i64, hoisted_ep: i64, iid: i64) -> bool {
    let op = m.in_op[iid]
    let mask = op_mask[op]
    let h_pre = fcfg.dom_pre[h_rpo]
    if (mask & 1) != 0 && !flicm_vreg_is_inv_ep(m, fcfg, sc, h_rpo, h_pre, hoisted_ep, m.in_a[iid]) { return false }
    if (mask & 2) != 0 && !flicm_vreg_is_inv_ep(m, fcfg, sc, h_rpo, h_pre, hoisted_ep, m.in_b[iid]) { return false }
    if (mask & 4) != 0 && !flicm_vreg_is_inv_ep(m, fcfg, sc, h_rpo, h_pre, hoisted_ep, m.in_c[iid]) { return false }
    if (mask & 8) != 0 { return false }
    true
}

fn flicm_ensure_preheader(
    mut m: MirMod,
    fid: i64,
    fcfg: MirFastCfg,
    h_rpo: i64,
    in_loop: Vec[i64],
    in_ep: i64
) -> i64 {
    if h_rpo == 0 { return -1 }
    let hdr_bb = fcfg.rpo[h_rpo]
    let ps = fcfg.pred_start[h_rpo]
    let pl = fcfg.pred_len[h_rpo]

    var out_preds = Vec[i64].with_capacity(pl)
    var k: i64 = 0
    while k < pl {
        let pr = fcfg.preds[ps + k]
        if in_loop[pr] != in_ep {
            out_preds.push(pr)
        }
        k += 1
    }
    if out_preds.len() == 0 { return -1 }

    if out_preds.len() == 1 {
        let p_bb = fcfg.rpo[out_preds[0]]
        let p_term = m.bb_last[p_bb]
        if p_term >= 0 && m.in_op[p_term] == MOP_JMP && m.in_imm[p_term] == hdr_bb {
            return p_bb
        }
    }

    let pre_bb = mir_add_bb(mut m, fid)
    let _ = mir_emit(mut m, pre_bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, hdr_bb)

    if out_preds.len() == 1 {
        let p_bb = fcfg.rpo[out_preds[0]]
        let _ = mir_redirect_term(mut m, p_bb, hdr_bb, pre_bb)
        phi_replace_pred(mut m, hdr_bb, p_bb, pre_bb)
        return pre_bb
    }

    var phi_iid = m.bb_first[hdr_bb]
    while phi_iid >= 0 && m.in_op[phi_iid] == MOP_PHI {
        var pbbs = Vec[i64].with_capacity(out_preds.len())
        var pvals = Vec[i64].with_capacity(out_preds.len())
        var all_same = true
        var first_val: i64 = -1
        var oi: i64 = 0
        while oi < out_preds.len() {
            let p_bb = fcfg.rpo[out_preds[oi]]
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
        let p_bb = fcfg.rpo[out_preds[oi]]
        let _ = mir_redirect_term(mut m, p_bb, hdr_bb, pre_bb)
        oi += 1
    }

    pre_bb
}

pub fn opt_licm(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var sc = mir_scratch_new(m.bb_first.len(), m.vreg_ty.len())
    var fcfg = mir_fcfg_new()
    var ctx = opt_ctx_new(m, 64, 64)
    opt_licm_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
}

@hot
fn opt_licm_fast(mut m: MirMod, fid: i64, mut fcfg: MirFastCfg, mut sc: MirScratch, mut ctx: OptCtx) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var total_hoisted: i64 = 0

    var pass: i64 = 0
    while pass < 8 {
        pass += 1
        mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
        if fcfg.n_rpo == 0 || !fcfg.has_retreating { break }
        mir_fcfg_ensure(m, fid, CFG_LOOPS, mut fcfg, mut sc)
        if !fcfg.has_loops { break }
        let n_rpo = fcfg.n_rpo

        ctx.licm_hdrs.clear()
        var r: i64 = 0
        while r < n_rpo {
            if fcfg.is_loop_hdr[r] != 0 {
                ctx.licm_hdrs.push(r)
            }
            r += 1
        }
        if ctx.licm_hdrs.len() == 0 { break }

        var si: i64 = 1
        while si < ctx.licm_hdrs.len() {
            let key = ctx.licm_hdrs[si]
            let kd = fcfg.loop_depth[key]
            var sj = si - 1
            while sj >= 0 &&
                  (fcfg.loop_depth[ctx.licm_hdrs[sj]] < kd ||
                   (fcfg.loop_depth[ctx.licm_hdrs[sj]] == kd && ctx.licm_hdrs[sj] < key))
            {
                ctx.licm_hdrs[sj + 1] = ctx.licm_hdrs[sj]
                sj -= 1
            }
            ctx.licm_hdrs[sj + 1] = key
            si += 1
        }

        opt_vec_fill(mut sc.tmp1, n_rpo, 0)
        var in_ep: i64 = 0

        var pass_hoisted: i64 = 0
        var cfg_dirty = false
        var hi: i64 = 0
        while hi < ctx.licm_hdrs.len() && !cfg_dirty {
            let h = ctx.licm_hdrs[hi]
            if h > 0 {
                in_ep += 1
                ctx.licm_work.clear()
                ctx.licm_blocks.clear()
                sc.tmp1[h] = in_ep
                ctx.licm_blocks.push(h)

                let h_pre = fcfg.dom_pre[h]
                let h_end = fcfg.dom_end[h]
                let ps = fcfg.pred_start[h]
                let pl = fcfg.pred_len[h]
                var pk: i64 = 0
                while pk < pl {
                    let u = fcfg.preds[ps + pk]
                    let u_pre = fcfg.dom_pre[u]
                    if h_pre <= u_pre && u_pre < h_end && sc.tmp1[u] != in_ep {
                        sc.tmp1[u] = in_ep
                        ctx.licm_blocks.push(u)
                        ctx.licm_work.push(u)
                    }
                    pk += 1
                }
                while ctx.licm_work.len() > 0 {
                    let cur = ctx.licm_work.pop()
                    let cps = fcfg.pred_start[cur]
                    let cpl = fcfg.pred_len[cur]
                    var ck: i64 = 0
                    while ck < cpl {
                        let p = fcfg.preds[cps + ck]
                        if sc.tmp1[p] != in_ep {
                            sc.tmp1[p] = in_ep
                            ctx.licm_blocks.push(p)
                            ctx.licm_work.push(p)
                        }
                        ck += 1
                    }
                }

                var li: i64 = 1
                while li < ctx.licm_blocks.len() {
                    let kv = ctx.licm_blocks[li]
                    var lj = li - 1
                    while lj >= 0 && ctx.licm_blocks[lj] > kv {
                        ctx.licm_blocks[lj + 1] = ctx.licm_blocks[lj]
                        lj -= 1
                    }
                    ctx.licm_blocks[lj + 1] = kv
                    li += 1
                }

                var reducible = true
                var loop_writes_mem = false
                var elem_only_stores = true
                li = 0
                while li < ctx.licm_blocks.len() {
                    let lr = ctx.licm_blocks[li]
                    let lr_pre = fcfg.dom_pre[lr]
                    if h_pre > lr_pre || lr_pre >= h_end {
                        reducible = false
                        break
                    }
                    var iid = m.bb_first[fcfg.rpo[lr]]
                    while iid >= 0 {
                        let op = m.in_op[iid]
                        if (ctx.opt_flags[op] & 2) != 0 {
                            loop_writes_mem = true
                            if op == MOP_STORE_IDX || op == MOP_STORE {
                                if !is_vec_elem_store_idx_fast(m, iid, ctx.fn_kind) {
                                    elem_only_stores = false
                                }
                            } else {
                                elem_only_stores = false
                            }
                        }
                        iid = m.in_next[iid]
                    }
                    li += 1
                }

                if reducible {
                    let nvregs = m.vreg_ty.len()
                    let hdr_ep = mir_scratch_next_vr2(mut sc, nvregs)
                    if elem_only_stores || !loop_writes_mem {
                        var dr = fcfg.idom[h]
                        while dr >= 0 && dr != h {
                            var diid = m.bb_first[fcfg.rpo[dr]]
                            while diid >= 0 {
                                if m.in_op[diid] == MOP_LOAD && m.in_sub[diid] == MW_I64 &&
                                   (m.in_imm[diid] == 0 || m.in_imm[diid] == 8 || m.in_imm[diid] == 16)
                                {
                                    let la = m.in_a[diid]
                                    if la >= 0 && la < nvregs && is_vec_hdr_ptr(m, la) {
                                        sc.vr2_epoch[la] = hdr_ep
                                    }
                                }
                                diid = m.in_next[diid]
                            }
                            if dr == 0 { break }
                            dr = fcfg.idom[dr]
                        }
                    }

                    var must_body_r: i64 = -1
                    let hterm_l = m.bb_last[fcfg.rpo[h]]
                    if hterm_l >= 0 && m.in_op[hterm_l] == MOP_BR_ICMP && fcfg.pred_len[h] == 2 {
                        let ps_h = fcfg.pred_start[h]
                        let p0_h = fcfg.preds[ps_h]
                        let p1_h = fcfg.preds[ps_h + 1]
                        let out_pr = if sc.tmp1[p0_h] != in_ep { p0_h } else if sc.tmp1[p1_h] != in_ep { p1_h } else { -1 }
                        if out_pr >= 0 {
                            let out_bb = fcfg.rpo[out_pr]
                            var ha = m.in_a[hterm_l]
                            var hb = m.in_b[hterm_l]
                            if ha >= 0 && m.vreg_def[ha] >= 0 && m.in_bb[m.vreg_def[ha]] == fcfg.rpo[h] &&
                               m.in_op[m.vreg_def[ha]] == MOP_PHI
                            {
                                ha = phi_find_val(m, m.vreg_def[ha], out_bb)
                            }
                            if hb >= 0 && m.vreg_def[hb] >= 0 && m.in_bb[m.vreg_def[hb]] == fcfg.rpo[h] &&
                               m.in_op[m.vreg_def[hb]] == MOP_PHI
                            {
                                hb = phi_find_val(m, m.vreg_def[hb], out_bb)
                            }
                            if mir_is_const_i64(m, ha) && mir_is_const_i64(m, hb) {
                                let ev = eval_icmp_const(m.in_sub[hterm_l], mir_const_i64_val(m, ha), mir_const_i64_val(m, hb))
                                let taken_bb = if ev != 0 { mir_unpack_true_bb(m.in_imm[hterm_l]) } else { mir_unpack_false_bb(m.in_imm[hterm_l]) }
                                let tr = fcfg_bb_rpo(fcfg, sc, taken_bb)
                                if tr > 0 && sc.tmp1[tr] == in_ep && fcfg.pred_len[tr] == 1 {
                                    must_body_r = tr
                                }
                            }
                        }
                    }

                    ctx.licm_hoist.clear()
                    let hoisted_ep = mir_scratch_next_vr(mut sc, nvregs)
                    var grew = true
                    while grew {
                        grew = false
                        var lbi: i64 = 0
                        while lbi < ctx.licm_blocks.len() {
                            let br = ctx.licm_blocks[lbi]
                            let bb = fcfg.rpo[br]
                            var seen_trap_in_must = false
                            let is_must_bb = br == h || br == must_body_r
                            var iid = m.bb_first[bb]
                            while iid >= 0 {
                                let op = m.in_op[iid]
                                let fl = ctx.opt_flags[op]
                                let dst = m.in_dst[iid]
                                if dst >= 0 && dst < nvregs && sc.vr_epoch[dst] != hoisted_ep {
                                    var can_hoist = false
                                    if (fl & 1) != 0 {
                                        can_hoist = true
                                    } else if !loop_writes_mem &&
                                              (op == MOP_LOAD || op == MOP_LOAD_IDX || op == MOP_VLOAD)
                                    {
                                        if (is_must_bb && !seen_trap_in_must) ||
                                           (op == MOP_LOAD && licm_load_is_safe_base(m, iid)) ||
                                           (op == MOP_LOAD && m.in_sub[iid] == MW_I64 &&
                                            (m.in_imm[iid] == 0 || m.in_imm[iid] == 8 || m.in_imm[iid] == 16) &&
                                            m.in_a[iid] >= 0 && m.in_a[iid] < nvregs &&
                                            sc.vr2_epoch[m.in_a[iid]] == hdr_ep)
                                        {
                                            can_hoist = true
                                        }
                                    } else if loop_writes_mem && elem_only_stores &&
                                              op == MOP_LOAD && m.in_sub[iid] == MW_I64 &&
                                              (m.in_imm[iid] == 0 || m.in_imm[iid] == 8 || m.in_imm[iid] == 16)
                                    {
                                        let la = m.in_a[iid]
                                        if is_vec_hdr_ptr(m, la) {
                                            if (is_must_bb && !seen_trap_in_must) ||
                                               licm_load_is_safe_base(m, iid) ||
                                               (la >= 0 && la < nvregs && sc.vr2_epoch[la] == hdr_ep)
                                            {
                                                can_hoist = true
                                            }
                                        }
                                    }
                                    if can_hoist && flicm_inst_operands_inv_ep(m, ctx.op_mask, fcfg, sc, h, hoisted_ep, iid) {
                                        sc.vr_epoch[dst] = hoisted_ep
                                        ctx.licm_hoist.push(iid)
                                        if op == MOP_LOAD && m.in_sub[iid] == MW_I64 &&
                                           (m.in_imm[iid] == 0 || m.in_imm[iid] == 8 || m.in_imm[iid] == 16) &&
                                           m.in_a[iid] >= 0 && m.in_a[iid] < nvregs &&
                                           is_vec_hdr_ptr(m, m.in_a[iid])
                                        {
                                            sc.vr2_epoch[m.in_a[iid]] = hdr_ep
                                        }
                                        grew = true
                                    }
                                }
                                if is_must_bb && (fl & 4) != 0 {
                                    seen_trap_in_must = true
                                }
                                iid = m.in_next[iid]
                            }
                            lbi += 1
                        }
                    }

                    if ctx.licm_hoist.len() > 0 {
                        let old_n_bbs = m.bb_first.len()
                        let pre_bb = flicm_ensure_preheader(mut m, fid, fcfg, h, sc.tmp1, in_ep)
                        if pre_bb >= 0 {
                            let pre_term = m.bb_last[pre_bb]
                            var ki: i64 = 0
                            while ki < ctx.licm_hoist.len() {
                                mir_move_inst_before(mut m, ctx.licm_hoist[ki], pre_term)
                                ki += 1
                            }
                            pass_hoisted += ctx.licm_hoist.len()
                            if m.bb_first.len() != old_n_bbs {
                                mir_fcfg_invalidate(mut fcfg)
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

    // Fast pre-check: bail before building CFG if no live block ends in a self tail-call candidate
    var maybe_tco = false
    var scan_bb = m.fn_bb_first[fid]
    while scan_bb >= 0 {
        if m.bb_dead[scan_bb] == 0 {
            let term = m.bb_last[scan_bb]
            if term >= 0 {
                let top = m.in_op[term]
                if top == MOP_TAILCALL && m.in_imm[term] == fid && m.in_aux_len[term] == nparams {
                    maybe_tco = true
                    break
                } else if top == MOP_RET {
                    let prev = m.in_prev[term]
                    if prev >= 0 && m.in_op[prev] == MOP_CALL &&
                       m.in_imm[prev] == fid && m.in_aux_len[prev] == nparams
                    {
                        maybe_tco = true
                        break
                    }
                }
            }
        }
        scan_bb = m.bb_fn_next[scan_bb]
    }
    if !maybe_tco { return 0 }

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

fn count_fn_hot_insts(m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let rpo = mir_fn_bbs(m, fid)
    var cnt: i64 = 0
    var ri: i64 = 0
    while ri < rpo.len() {
        let bb = rpo[ri]
        if !mir_bb_is_trap(m, bb) {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                cnt += 1
                iid = m.in_next[iid]
            }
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
    var fn_kind = build_fn_kind(m)
    var inlined_into = Bytes.zeroed(n_fns)
    opt_inline_fast(mut m, fn_kind, mut inlined_into)
}

fn opt_inline_fast(mut m: MirMod, fn_kind: Vec[i64], mut inlined_into: Bytes) -> i64 {
    let n_fns = m.fn_names.len()
    if n_fns == 0 { return 0 }

    var any_hot = false
    var fid0: i64 = 0
    while fid0 < n_fns {
        if m.fn_entry_bb[fid0] >= 0 && (m.fn_flags[fid0] & MF_HOT) != 0 {
            any_hot = true
            break
        }
        fid0 += 1
    }

    var total_inlined: i64 = 0
    var round: i64 = if any_hot { 0 } else { 1 }
    var ordinary_limit = INLINE_MAX_MODULE
    var fn_size = Vec[i64].zeroed(n_fns)
    var fn_hot_size = Vec[i64].zeroed(n_fns)
    var fn_calls = Vec[i64].zeroed(n_fns)
    var fn_rec = Vec[i64].zeroed(n_fns)

    while round < 4 && total_inlined < ordinary_limit {
        let priority = round == 0
        let allow_loop_hot = round == 2
        let limit = if priority { INLINE_HOT_MAX_MODULE } else { ordinary_limit }
        let attr_limit = if priority { INLINE_HOT_ATTR_LIMIT } else { INLINE_ATTR_LIMIT }
        let caller_limit = if priority { INLINE_HOT_CALLER_MAX } else { INLINE_CALLER_MAX_INSTS }

        // Single linear pass over live blocks to compute size, hot size, self-recursion, and call counts
        var fid: i64 = 0
        while fid < n_fns {
            fn_size[fid] = 0
            fn_hot_size[fid] = 0
            fn_calls[fid] = 0
            fn_rec[fid] = 0
            fid += 1
        }
        fid = 0
        while fid < n_fns {
            if m.fn_entry_bb[fid] >= 0 {
                var sz: i64 = 0
                var hsz: i64 = 0
                var is_rec: i64 = 0
                var cbb = m.fn_bb_first[fid]
                while cbb >= 0 {
                    if m.bb_dead[cbb] == 0 {
                        let is_trap = mir_bb_is_trap(m, cbb)
                        var ci = m.bb_first[cbb]
                        while ci >= 0 {
                            sz += 1
                            if !is_trap { hsz += 1 }
                            let op = m.in_op[ci]
                            if op == MOP_CALL || op == MOP_TAILCALL {
                                let tgt = m.in_imm[ci]
                                if tgt == fid { is_rec = 1 }
                                if tgt >= 0 && tgt < n_fns {
                                    fn_calls[tgt] = fn_calls[tgt] + 1
                                }
                            }
                            ci = m.in_next[ci]
                        }
                    }
                    cbb = m.bb_fn_next[cbb]
                }
                fn_size[fid] = sz
                fn_hot_size[fid] = hsz
                fn_rec[fid] = is_rec
            }
            fid += 1
        }

        var round_inlined: i64 = 0
        var growth = 0
        var orig_bbs = Vec[i64].with_capacity(32)
        fid = 0
        while fid < n_fns && total_inlined < limit {
            if m.fn_entry_bb[fid] >= 0 && (!priority || (m.fn_flags[fid] & MF_HOT) != 0) {
                var caller_inlines: i64 = 0
                var caller_size = fn_size[fid]
                var caller_hot = fn_hot_size[fid]
                orig_bbs.clear()
                var scan_bb = m.fn_bb_first[fid]
                while scan_bb >= 0 {
                    if m.bb_dead[scan_bb] == 0 {
                        orig_bbs.push(scan_bb)
                    }
                    scan_bb = m.bb_fn_next[scan_bb]
                }
                var obi: i64 = 0
                while obi < orig_bbs.len() && caller_inlines < INLINE_MAX_PER_CALLER && total_inlined < limit {
                    var bb = orig_bbs[obi]
                    while bb >= 0 && caller_inlines < INLINE_MAX_PER_CALLER && total_inlined < limit {
                        var next_cont: i64 = -1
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
                                        let chot = fn_hot_size[callee]
                                        let ckind = fn_kind[callee]
                                        let forbidden = (cflags & (MF_NOINLINE | MF_COLD)) != 0 || (ckind & FNK_COLD_GROW) != 0
                                        let tiny_callee = !priority && csize > 0 && csize <= 12
                                        let loop_hot = allow_loop_hot && m.bb_loop_depth[bb] > 0 &&
                                                       (ckind & FNK_STD_PREFIX) == 0 &&
                                                       ((fn_calls[callee] == 1 && chot > 0 && chot <= 320) ||
                                                        (fn_calls[callee] <= 2 && chot > 0 && chot <= 160))
                                        let small_callee = !priority && csize > 0 && csize <= INLINE_SMALL_LIMIT
                                        let want_inline = ((cflags & MF_INLINE) != 0 && csize <= attr_limit) ||
                                                          tiny_callee || small_callee || loop_hot
                                        let fits_budget =
                                            (if tiny_callee { true }
                                             else if loop_hot { caller_hot + chot <= 1400 }
                                             else if small_callee { caller_hot + chot <= 1100 }
                                             else { caller_size + csize <= caller_limit }) &&
                                            (!priority || growth + csize <= INLINE_HOT_MAX_GROWTH)
                                        let ret_ok = m.in_dst[iid] < 0 || m.fn_ret_ty[callee] != MT_VOID
                                        if !forbidden && want_inline && fits_budget && ret_ok {
                                            let cont_id = m.bb_first.len()
                                            if inline_call_site(mut m, fid, bb, iid, callee) {
                                                m.bb_loop_depth[cont_id] = m.bb_loop_depth[bb]
                                                inlined_into[fid] = 1
                                                growth += csize
                                                caller_inlines += 1
                                                caller_size += csize
                                                caller_hot += chot
                                                fn_size[fid] = caller_size
                                                fn_hot_size[fid] = caller_hot
                                                // Fast check if inlined callee could have introduced a self-call to `fid`
                                                if fn_rec[fid] == 0 {
                                                    var rbb = m.fn_bb_first[callee]
                                                    while rbb >= 0 {
                                                        if m.bb_dead[rbb] == 0 {
                                                            var ri = m.bb_first[rbb]
                                                            while ri >= 0 {
                                                                let rop = m.in_op[ri]
                                                                if (rop == MOP_CALL || rop == MOP_TAILCALL) && m.in_imm[ri] == fid {
                                                                    fn_rec[fid] = 1
                                                                    break
                                                                }
                                                                ri = m.in_next[ri]
                                                            }
                                                            if fn_rec[fid] != 0 { break }
                                                        }
                                                        rbb = m.bb_fn_next[rbb]
                                                    }
                                                }
                                                round_inlined += 1
                                                total_inlined += 1
                                                next_cont = cont_id
                                                break
                                            }
                                        }
                                    }
                                }
                                iid = nxt
                            }
                        }
                        bb = next_cont
                    }
                    obi += 1
                }
            }
            fid += 1
        }

        if priority { ordinary_limit += round_inlined }
        else if round_inlined == 0 && round >= 2 { break }
        round += 1
    }

    total_inlined
}

// 1-level bounded recursive self-inlining for tiny direct self-recursive functions
// (<= 28 insts, 1..2 self-calls, no alloca): cuts recursive call overhead by 50-75%!
pub fn opt_self_inline(mut m: MirMod) -> i64 {
    let n_fns = m.fn_names.len()
    var total: i64 = 0
    var fid: i64 = 0
    while fid < n_fns {
        if m.fn_entry_bb[fid] >= 0 && (m.fn_flags[fid] & (MF_NOINLINE | MF_COLD)) == 0 &&
           !str.eq(m.fn_names.get(fid), "main")
        {
            // Cheap pre-check over live blocks: require <= 28 insts, 1..2 self calls, no alloca/tailcall
            var pre_cnt: i64 = 0
            var pre_self: i64 = 0
            var pre_bad = false
            var pbb = m.fn_bb_first[fid]
            while pbb >= 0 && !pre_bad {
                if m.bb_dead[pbb] == 0 {
                    var pi = m.bb_first[pbb]
                    while pi >= 0 {
                        let op = m.in_op[pi]
                        if op == MOP_ALLOCA || op == MOP_TAILCALL || op == MOP_TAILCALL_IND {
                            pre_bad = true
                            break
                        }
                        pre_cnt += 1
                        if pre_cnt > 28 { pre_bad = true; break }
                        if op == MOP_CALL && m.in_imm[pi] == fid {
                            pre_self += 1
                            if pre_self > 2 { pre_bad = true; break }
                        }
                        pi = m.in_next[pi]
                    }
                }
                pbb = m.bb_fn_next[pbb]
            }
            if pre_bad || pre_self == 0 {
                fid += 1
                continue
            }
            let orig_bbs = mir_fn_bbs(m, fid)
            let nparams = m.fn_nparams[fid]
            var inst_cnt: i64 = 0
            var has_bad = false
            var self_calls_bb = Vec[i64].with_capacity(2)
            var self_calls_iid = Vec[i64].with_capacity(2)

            // Snapshot original CFG instructions before any mutation
            var s_bb_st = Vec[i64].with_capacity(orig_bbs.len())
            var s_bb_ln = Vec[i64].with_capacity(orig_bbs.len())
            var s_op = Vec[i64].with_capacity(32)
            var s_ty = Vec[i64].with_capacity(32)
            var s_sub = Vec[i64].with_capacity(32)
            var s_dst = Vec[i64].with_capacity(32)
            var s_a = Vec[i64].with_capacity(32)
            var s_b = Vec[i64].with_capacity(32)
            var s_c = Vec[i64].with_capacity(32)
            var s_imm = Vec[i64].with_capacity(32)
            var s_aux_st = Vec[i64].with_capacity(32)
            var s_aux_ln = Vec[i64].with_capacity(32)
            var s_aux_a = Vec[i64].with_capacity(32)
            var s_aux_b = Vec[i64].with_capacity(32)

            var bi: i64 = 0
            while bi < orig_bbs.len() && !has_bad {
                let bb = orig_bbs[bi]
                s_bb_st.push(s_op.len())
                var iid = m.bb_first[bb]
                while iid >= 0 {
                    let op = m.in_op[iid]
                    if op == MOP_ALLOCA || op == MOP_TAILCALL || op == MOP_TAILCALL_IND {
                        has_bad = true
                        break
                    }
                    inst_cnt += 1
                    if inst_cnt > 28 { has_bad = true; break }
                    if op == MOP_CALL && m.in_imm[iid] == fid {
                        if m.in_aux_len[iid] != nparams { has_bad = true; break }
                        self_calls_bb.push(bb)
                        self_calls_iid.push(iid)
                    }
                    s_op.push(op)
                    s_ty.push(m.in_ty[iid])
                    s_sub.push(m.in_sub[iid])
                    s_dst.push(m.in_dst[iid])
                    s_a.push(m.in_a[iid])
                    s_b.push(m.in_b[iid])
                    s_c.push(m.in_c[iid])
                    s_imm.push(m.in_imm[iid])
                    let ast = m.in_aux_start[iid]
                    let aln = m.in_aux_len[iid]
                    s_aux_st.push(s_aux_a.len())
                    s_aux_ln.push(aln)
                    var ak: i64 = 0
                    while ak < aln {
                        s_aux_a.push(m.aux_a[ast + ak])
                        s_aux_b.push(m.aux_b[ast + ak])
                        ak += 1
                    }
                    iid = m.in_next[iid]
                }
                s_bb_ln.push(s_op.len() - s_bb_st[bi])
                bi += 1
            }

            if !has_bad && self_calls_iid.len() >= 1 && self_calls_iid.len() <= 2 {
                // Splice each snapshotted self-call site once (in reverse order so same-block
                // earlier call sites stay in their original block!)
                var ci = self_calls_iid.len() - 1
                while ci >= 0 {
                    let call_iid = self_calls_iid[ci]
                    let call_bb = m.in_bb[call_iid]
                    let call_dst = m.in_dst[call_iid]
                    let call_ty = m.in_ty[call_iid]

                    var call_args = Vec[i64].with_capacity(nparams)
                    let ast0 = m.in_aux_start[call_iid]
                    var ai: i64 = 0
                    while ai < nparams {
                        call_args.push(m.aux_a[ast0 + ai])
                        ai += 1
                    }

                    // 1. Split `call_bb` right after `call_iid` into `cont_bb`
                    let cont_bb = mir_add_bb(mut m, fid)
                    var cur = m.in_next[call_iid]
                    while cur >= 0 {
                        let nxt = m.in_next[cur]
                        mir_move_inst_end(mut m, cur, cont_bb)
                        cur = nxt
                    }
                    let cont_scnt = mir_bb_succ_count(m, cont_bb)
                    var sk: i64 = 0
                    while sk < cont_scnt {
                        let sbb = mir_bb_succ_at(m, cont_bb, sk)
                        phi_replace_pred(mut m, sbb, call_bb, cont_bb)
                        sk += 1
                    }
                    mir_remove_inst(mut m, call_iid)

                    // 2. Allocate cloned blocks and vregs from snapshot
                    var bb_map = HashMap.with_capacity(orig_bbs.len() * 2)
                    var vreg_map = HashMap.with_capacity(64)
                    bi = 0
                    while bi < orig_bbs.len() {
                        bb_map.insert(orig_bbs[bi], mir_add_bb(mut m, fid))
                        bi += 1
                    }
                    var si: i64 = 0
                    while si < s_op.len() {
                        let odst = s_dst[si]
                        if odst >= 0 {
                            if s_op[si] == MOP_ARG {
                                let pidx = s_imm[si]
                                if pidx >= 0 && pidx < nparams {
                                    vreg_map.insert(odst, call_args[pidx])
                                }
                            } else {
                                vreg_map.insert(odst, mir_new_vreg(mut m, m.vreg_ty[odst]))
                            }
                        }
                        si += 1
                    }

                    // 3. Emit cloned snapshot instructions
                    var ret_bbs = Vec[i64].with_capacity(4)
                    var ret_vals = Vec[i64].with_capacity(4)
                    bi = 0
                    while bi < orig_bbs.len() {
                        let new_bb = bb_map.get_or(orig_bbs[bi], -1)
                        let st = s_bb_st[bi]
                        let en = st + s_bb_ln[bi]
                        si = st
                        while si < en {
                            let op = s_op[si]
                            let ty = s_ty[si]
                            let sub = s_sub[si]
                            let odst = s_dst[si]
                            let ndst = if odst >= 0 { vreg_map.get_or(odst, -1) } else { -1 }
                            let imm = s_imm[si]
                            if op == MOP_ARG {
                                // mapped to call_args
                            } else if op == MOP_PHI {
                                let pst = s_aux_st[si]
                                let pln = s_aux_ln[si]
                                var pbbs = Vec[i64].with_capacity(pln)
                                var pvals = Vec[i64].with_capacity(pln)
                                var pk: i64 = 0
                                while pk < pln {
                                    let ob = s_aux_a[pst + pk]
                                    if bb_map.contains(ob) {
                                        pbbs.push(bb_map.get_or(ob, -1))
                                        pvals.push(inline_remap_v(vreg_map, s_aux_b[pst + pk]))
                                    }
                                    pk += 1
                                }
                                let _ = mir_emit_phi(mut m, new_bb, ty, ndst, pbbs, pvals)
                            } else if op == MOP_RET {
                                ret_bbs.push(new_bb)
                                ret_vals.push(inline_remap_v(vreg_map, s_a[si]))
                                let _ = mir_emit(mut m, new_bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, cont_bb)
                            } else if op == MOP_JMP {
                                let _ = mir_emit(mut m, new_bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, bb_map.get_or(imm, imm))
                            } else if op == MOP_BR {
                                let na = inline_remap_v(vreg_map, s_a[si])
                                let nt = bb_map.get_or(s_b[si], s_b[si])
                                let nf = bb_map.get_or(s_c[si], s_c[si])
                                let _ = mir_emit(mut m, new_bb, MOP_BR, MT_VOID, sub, -1, na, nt, nf, 0)
                            } else if op == MOP_BR_ICMP {
                                let na = inline_remap_v(vreg_map, s_a[si])
                                let nb = inline_remap_v(vreg_map, s_b[si])
                                let nt = bb_map.get_or(mir_unpack_true_bb(imm), mir_unpack_true_bb(imm))
                                let nf = bb_map.get_or(mir_unpack_false_bb(imm), mir_unpack_false_bb(imm))
                                let _ = mir_emit(mut m, new_bb, MOP_BR_ICMP, MT_VOID, sub, -1, na, nb, s_c[si], mir_pack_bb_pair(nt, nf))
                            } else if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT || op == MOP_SYSCALL {
                                let pst = s_aux_st[si]
                                let pln = s_aux_ln[si]
                                var nargs = Vec[i64].with_capacity(pln)
                                var pk: i64 = 0
                                while pk < pln {
                                    nargs.push(inline_remap_v(vreg_map, s_aux_a[pst + pk]))
                                    pk += 1
                                }
                                let mask = mir_op_vreg_mask(op)
                                let na = if (mask & 1) != 0 { inline_remap_v(vreg_map, s_a[si]) } else { -1 }
                                let cloned = mir_emit_call(mut m, new_bb, op, ty, ndst, na, imm, nargs)
                                m.in_sub[cloned] = sub
                            } else {
                                let mask = mir_op_vreg_mask(op)
                                let na = if (mask & 1) != 0 { inline_remap_v(vreg_map, s_a[si]) } else { s_a[si] }
                                let nb = if (mask & 2) != 0 { inline_remap_v(vreg_map, s_b[si]) } else { s_b[si] }
                                let nc = if (mask & 4) != 0 { inline_remap_v(vreg_map, s_c[si]) } else { s_c[si] }
                                let _ = mir_emit(mut m, new_bb, op, ty, sub, ndst, na, nb, nc, imm)
                            }
                            si += 1
                        }
                        bi += 1
                    }

                    // 4. Wire call_bb -> cloned entry, and return values -> cont_bb
                    let _ = mir_emit(mut m, call_bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, bb_map.get_or(orig_bbs[0], -1))
                    if ret_bbs.len() == 1 {
                        if call_dst >= 0 && ret_vals[0] >= 0 {
                            mir_replace_all_uses(mut m, fid, call_dst, ret_vals[0])
                        }
                    } else if ret_bbs.len() > 1 {
                        if call_dst >= 0 {
                            let _ = mir_emit_phi(mut m, cont_bb, call_ty, call_dst, ret_bbs, ret_vals)
                        }
                    }
                    total += 1
                    ci -= 1
                }
            }
        }
        fid += 1
    }
    total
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
    let op_mask = mir_op_mask_table()
    var live = Bytes.zeroed(m.in_op.len())
    var work = Vec[i64].with_capacity(64)
    dce_sweep(mut m, fid, op_mask, mut live, mut work)
}

@hot
fn dce_mark_work(
    op_mask: Bytes,
    in_op: Vec[i64],
    in_a: Vec[i64],
    in_b: Vec[i64],
    in_c: Vec[i64],
    in_aux_start: Vec[i64],
    in_aux_len: Vec[i64],
    aux_a: Vec[i64],
    aux_b: Vec[i64],
    vreg_def: Vec[i64],
    mut live: Bytes,
    mut work: Vec[i64]
) {
    if op_mask.len() < 256 { return }
    if (in_op.len() | in_a.len() | in_b.len() | in_c.len() | in_aux_start.len() |
        in_aux_len.len() | aux_a.len() | aux_b.len() | vreg_def.len() | live.len()) < 0
    {
        return
    }

    while work.len() > 0 {
        let iid = work.pop()
        let op = in_op[iid]
        let mask = op_mask[op]
        if (mask & 1) != 0 {
            let v = in_a[iid]
            if v >= 0 {
                let d = vreg_def[v]
                if d >= 0 && live[d] == 0 { live[d] = 1; work.push(d) }
            }
        }
        if (mask & 2) != 0 {
            let v = in_b[iid]
            if v >= 0 {
                let d = vreg_def[v]
                if d >= 0 && live[d] == 0 { live[d] = 1; work.push(d) }
            }
        }
        if (mask & 4) != 0 {
            let v = in_c[iid]
            if v >= 0 {
                let d = vreg_def[v]
                if d >= 0 && live[d] == 0 { live[d] = 1; work.push(d) }
            }
        }
        if (mask & 8) != 0 {
            var j = in_aux_start[iid]
            let end = j + in_aux_len[iid]
            if op == MOP_PHI {
                while j < end {
                    let v = aux_b[j]
                    if v >= 0 {
                        let d = vreg_def[v]
                        if d >= 0 && live[d] == 0 { live[d] = 1; work.push(d) }
                    }
                    j += 1
                }
            } else {
                while j < end {
                    let v = aux_a[j]
                    if v >= 0 {
                        let d = vreg_def[v]
                        if d >= 0 && live[d] == 0 { live[d] = 1; work.push(d) }
                    }
                    j += 1
                }
            }
        }
    }
}

@hot
fn dce_sweep(mut m: MirMod, fid: i64, op_mask: Bytes, mut live: Bytes, mut work: Vec[i64]) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    while live.len() < m.in_op.len() { live.push(0) }
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                if (op_mask[op] & 16) != 0 || op == MOP_ARG {
                    live[iid] = 1
                    work.push(iid)
                }
                iid = m.in_next[iid]
            }
        }
        bb = m.bb_fn_next[bb]
    }
    dce_mark_work(
        op_mask,
        m.in_op, m.in_a, m.in_b, m.in_c, m.in_aux_start, m.in_aux_len,
        m.aux_a, m.aux_b, m.vreg_def, mut live, mut work
    )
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
    var sc = mir_scratch_new(m.bb_first.len(), m.vreg_ty.len())
    var fcfg = mir_fcfg_new()
    opt_cfg_simplify_fast(mut m, fid, mut fcfg, mut sc, true)
}

@hot
fn opt_cfg_simplify_fast(
    mut m: MirMod,
    fid: i64,
    mut fcfg: MirFastCfg,
    mut sc: MirScratch,
    always_copy_prop: bool
) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let entry = m.fn_entry_bb[fid]

    // Fast path for clean 1-block functions: zero CFG simplifications possible!
    if m.fn_bb_first[fid] == entry && m.bb_fn_next[entry] < 0 && mir_bb_succ_count(m, entry) == 0 {
        if always_copy_prop {
            let _ = opt_copy_prop_fast(mut m, fid, mut sc)
        }
        return 0
    }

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

        if changed > 0 {
            mir_fcfg_invalidate(mut fcfg)
        }

        // 2. Remove unreachable blocks and prune stale PHI edges
        mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
        bb = m.fn_bb_first[fid]
        while bb >= 0 {
            if m.bb_dead[bb] == 0 && bb != entry {
                let r = fcfg_bb_rpo(fcfg, sc, bb)
                if r < 0 {
                    mir_mark_bb_dead(mut m, bb)
                    changed += 1
                }
            }
            bb = m.bb_fn_next[bb]
        }
        changed += mir_prune_phi_edges_fcfg(mut m, fcfg, mut sc)

        // 3. Merge whole single-predecessor jump chains
        var did_merge = false
        var has_phi_merge = false
        var uf_ep: i64 = 0
        var r: i64 = 0
        while r < fcfg.n_rpo {
            let bb_a = fcfg.rpo[r]
            let term_a = m.bb_last[bb_a]
            if term_a >= 0 && m.in_op[term_a] == MOP_JMP {
                let bb_b = m.in_imm[term_a]
                if bb_b != bb_a && bb_b != entry && bb_b >= 0 {
                    let rb = fcfg_bb_rpo(fcfg, sc, bb_b)
                    if rb >= 0 && fcfg.pred_len[rb] == 1 {
                        var piid = m.bb_first[bb_b]
                        while piid >= 0 && m.in_op[piid] == MOP_PHI {
                            let pnxt = m.in_next[piid]
                            let dst = m.in_dst[piid]
                            let val = if m.in_aux_len[piid] > 0 { m.aux_b[m.in_aux_start[piid]] } else { -1 }
                            if dst >= 0 && val >= 0 && val != dst {
                                if !has_phi_merge {
                                    uf_ep = mir_scratch_next_vr(mut sc, m.vreg_ty.len())
                                    has_phi_merge = true
                                }
                                uf_merge(mut sc, uf_ep, dst, val)
                            }
                            mir_remove_inst(mut m, piid)
                            piid = pnxt
                        }

                        mir_remove_inst(mut m, term_a)
                        var biid = m.bb_first[bb_b]
                        while biid >= 0 {
                            let bnxt = m.in_next[biid]
                            mir_move_inst_end(mut m, biid, bb_a)
                            biid = bnxt
                        }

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
                        continue
                    }
                }
            }
            r += 1
        }

        if did_merge {
            if has_phi_merge {
                mir_apply_uf(mut m, fid, mut sc, uf_ep)
            }
            mir_fcfg_invalidate(mut fcfg)
            total_changes += changed
            continue
        }

        // 4. Eliminate empty jump-only trampoline blocks (`P -> T -> S`)
        opt_vec_fill(mut sc.tmp1, fcfg.n_rpo, 0)
        var did_tramp = false
        r = 1
        while r < fcfg.n_rpo {
            let bb_t = fcfg.rpo[r]
            if bb_t != entry && sc.tmp1[r] == 0 {
                let first_t = m.bb_first[bb_t]
                let last_t = m.bb_last[bb_t]
                if first_t >= 0 && first_t == last_t && m.in_op[first_t] == MOP_JMP {
                    let bb_s = m.in_imm[first_t]
                    if bb_s != bb_t && bb_s >= 0 && m.bb_dead[bb_s] == 0 {
                        let ps = fcfg.pred_start[r]
                        let pl = fcfg.pred_len[r]
                        var safe = true
                        var phi_iid = m.bb_first[bb_s]
                        while phi_iid >= 0 && m.in_op[phi_iid] == MOP_PHI && safe {
                            let val_t = phi_find_val(m, phi_iid, bb_t)
                            if val_t < 0 {
                                safe = false
                            } else {
                                var pk: i64 = 0
                                while pk < pl {
                                    let p_bb = fcfg.rpo[fcfg.preds[ps + pk]]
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
                            phi_iid = m.bb_first[bb_s]
                            while phi_iid >= 0 && m.in_op[phi_iid] == MOP_PHI {
                                let val_t = phi_find_val(m, phi_iid, bb_t)
                                let _ = phi_remove_pred_inst(mut m, phi_iid, bb_t)
                                var pk: i64 = 0
                                while pk < pl {
                                    let p_bb = fcfg.rpo[fcfg.preds[ps + pk]]
                                    if !phi_has_pred_inst(m, phi_iid, p_bb) {
                                        phi_add_entry_inst(mut m, phi_iid, p_bb, val_t)
                                    }
                                    pk += 1
                                }
                                phi_iid = m.in_next[phi_iid]
                            }

                            var pk: i64 = 0
                            while pk < pl {
                                let p_bb = fcfg.rpo[fcfg.preds[ps + pk]]
                                let _ = mir_redirect_term(mut m, p_bb, bb_t, bb_s)
                                pk += 1
                            }

                            mir_mark_bb_dead(mut m, bb_t)
                            let sr = fcfg_bb_rpo(fcfg, sc, bb_s)
                            if sr >= 0 { sc.tmp1[sr] = 1 }
                            changed += 1
                            did_tramp = true
                        }
                    }
                }
            }
            r += 1
        }

        if did_tramp {
            mir_fcfg_invalidate(mut fcfg)
        }
        total_changes += changed
        if changed == 0 { break }
    }

    if total_changes > 0 || always_copy_prop {
        let _ = opt_copy_prop_fast(mut m, fid, mut sc)
    }
    total_changes
}

// ===========================================================================
// 11. Pass 10: Function Leaf Attribute Analysis (`opt_analyze_leaf`)
// ===========================================================================

/// Sets `MF_LEAF` on every defined function containing zero `MOP_CALL`,
/// `MOP_CALL_IND`, `MOP_CALL_EXT`, `MOP_SYSCALL`, or `MOP_FIBER_SWAP`
/// instructions, and clears `MF_LEAF` otherwise.
pub fn opt_analyze_leaf(mut m: MirMod) {
    var sc = mir_scratch_new(m.bb_first.len(), 0)
    var fcfg = mir_fcfg_new()
    opt_analyze_leaf_fast(mut m, mut fcfg, mut sc)
}

fn opt_analyze_leaf_fast(mut m: MirMod, mut fcfg: MirFastCfg, mut sc: MirScratch) {
    let n_fns = m.fn_names.len()
    var fid: i64 = 0
    while fid < n_fns {
        let entry = m.fn_entry_bb[fid]
        if entry >= 0 {
            var is_leaf = true
            if mir_bb_succ_count(m, entry) == 0 {
                var iid = m.bb_first[entry]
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
            } else {
                mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
                var bi: i64 = 0
                while bi < fcfg.n_rpo && is_leaf {
                    let bb = fcfg.rpo[bi]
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

fn mir_refresh_loop_depths_fast(mut m: MirMod, mut fcfg: MirFastCfg, mut sc: MirScratch, also_leaf: bool) {
    let n_fns = m.fn_names.len()
    var fid: i64 = 0
    while fid < n_fns {
        let entry = m.fn_entry_bb[fid]
        if entry >= 0 {
            if mir_bb_succ_count(m, entry) == 0 {
                m.bb_loop_depth[entry] = 0
                if also_leaf {
                    var is_leaf = true
                    var iid = m.bb_first[entry]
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
                    if is_leaf { m.fn_flags[fid] = m.fn_flags[fid] | MF_LEAF }
                    else { m.fn_flags[fid] = m.fn_flags[fid] & (MF_LEAF ^ -1) }
                }
            } else {
                mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
                if fcfg.has_retreating {
                    mir_fcfg_ensure(m, fid, CFG_LOOPS, mut fcfg, mut sc)
                    mir_fcfg_apply_loop_depths(mut m, fcfg)
                } else {
                    var r: i64 = 0
                    while r < fcfg.n_rpo {
                        m.bb_loop_depth[fcfg.rpo[r]] = 0
                        r += 1
                    }
                }
                if also_leaf {
                    var is_leaf = true
                    var r: i64 = 0
                    while r < fcfg.n_rpo && is_leaf {
                        var iid = m.bb_first[fcfg.rpo[r]]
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
                        r += 1
                    }
                    if is_leaf { m.fn_flags[fid] = m.fn_flags[fid] | MF_LEAF }
                    else { m.fn_flags[fid] = m.fn_flags[fid] & (MF_LEAF ^ -1) }
                }
            }
        }
        fid += 1
    }
}

fn mir_refresh_loop_depths(mut m: MirMod) {
    var sc = mir_scratch_new(m.bb_first.len(), 0)
    var fcfg = mir_fcfg_new()
    mir_refresh_loop_depths_fast(mut m, mut fcfg, mut sc, false)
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

// ===========================================================================
// 12. Pass 11: Dominator-Scoped Branch-Fact Simplification (`opt_dom_simplify`)
// ===========================================================================

fn dom_same_val(m: MirMod, v1: i64, v2: i64) -> bool {
    if v1 == v2 { return true }
    if mir_is_const_i64(m, v1) && mir_is_const_i64(m, v2) {
        return mir_const_i64_val(m, v1) == mir_const_i64_val(m, v2)
    }
    false
}

// Evaluates whether known fact `(fcc, fa, fb)` implies comparison `(cc, a, b)`:
// returns 1 (provably true), 0 (provably false), or -1 (unknown).
fn dom_fact_implies(m: MirMod, fcc: i64, fa: i64, fb: i64, cc: i64, a: i64, b: i64) -> i64 {
    var eff_cc = cc
    if dom_same_val(m, fa, a) && dom_same_val(m, fb, b) {
        // direct order
    } else if dom_same_val(m, fa, b) && dom_same_val(m, fb, a) {
        eff_cc = mir_cc_swap(cc)
    } else {
        return -1
    }
    if fcc == eff_cc { return 1 }
    if fcc == mir_cc_invert(eff_cc) { return 0 }
    if fcc == CC_EQ {
        if eff_cc == CC_SLE || eff_cc == CC_SGE || eff_cc == CC_ULE || eff_cc == CC_UGE { return 1 }
        if eff_cc == CC_SLT || eff_cc == CC_SGT || eff_cc == CC_ULT || eff_cc == CC_UGT { return 0 }
    } else if fcc == CC_SLT {
        if eff_cc == CC_SLE || eff_cc == CC_NE { return 1 }
        if eff_cc == CC_EQ || eff_cc == CC_SGT { return 0 }
        if (eff_cc == CC_ULT || eff_cc == CC_ULE) &&
           mir_known_small_nonneg(m, fa, 5) && mir_known_small_nonneg(m, fb, 5)
        {
            return 1
        }
    } else if fcc == CC_SLE {
        if eff_cc == CC_ULE &&
           mir_known_small_nonneg(m, fa, 5) && mir_known_small_nonneg(m, fb, 5)
        {
            return 1
        }
    } else if fcc == CC_SGT {
        if eff_cc == CC_SGE || eff_cc == CC_NE { return 1 }
        if eff_cc == CC_EQ || eff_cc == CC_SLT { return 0 }
    } else if fcc == CC_ULT {
        if eff_cc == CC_ULE || eff_cc == CC_NE { return 1 }
        if eff_cc == CC_EQ || eff_cc == CC_UGT { return 0 }
    } else if fcc == CC_UGT {
        if eff_cc == CC_UGE || eff_cc == CC_NE { return 1 }
        if eff_cc == CC_EQ || eff_cc == CC_ULT { return 0 }
    }
    -1
}

@inline
fn dom_pair_hash(m: MirMod, a: i64, b: i64) -> i64 {
    let ca = mir_is_const_i64(m, a)
    let cb = mir_is_const_i64(m, b)
    var ka = if ca { mir_const_i64_val(m, a) } else { a }
    var kb = if cb { mir_const_i64_val(m, b) } else { b }
    var ta: i64 = if ca { 1 } else { 0 }
    var tb: i64 = if cb { 1 } else { 0 }
    if ta > tb || (ta == tb && ka > kb) {
        let tk = ka; ka = kb; kb = tk
        let tt = ta; ta = tb; tb = tt
    }
    var h = (ta | (tb << 1)) ^ ka ^ (kb << 13) ^ (kb >> 7)
    h = h ^ (h >> 17) ^ (h << 7)
    h ^ (h >> 11)
}

@inline
fn dom_bool_hash(v: i64) -> i64 {
    let h = v ^ (v >> 16) ^ (v << 7)
    h ^ (h >> 11)
}

/// Propagates single-predecessor branch facts along the dominator tree in O(N) time
/// via iterative dominator-tree DFS and persistent self-unwinding scoped hash tables.
pub fn opt_dom_simplify(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var sc = mir_scratch_new(m.bb_first.len(), 0)
    var fcfg = mir_fcfg_new()
    var ctx = opt_ctx_new(m, 64, 128)
    opt_dom_simplify_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
}

@hot
fn opt_dom_simplify_fast(mut m: MirMod, fid: i64, mut fcfg: MirFastCfg, mut sc: MirScratch, mut ctx: OptCtx) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
    let n_rpo = fcfg.n_rpo
    if n_rpo <= 1 { return 0 }

    // Collect dominating edge facts: (target_rpo, cc, a, b)
    ctx.dom_f_rpo.clear()
    ctx.dom_f_cc.clear()
    ctx.dom_f_a.clear()
    ctx.dom_f_b.clear()

    var r: i64 = 0
    while r < n_rpo {
        let bb = fcfg.rpo[r]
        let term = m.bb_last[bb]
        if term >= 0 && m.in_op[term] == MOP_BR_ICMP {
            let tbb = mir_unpack_true_bb(m.in_imm[term])
            let fbb = mir_unpack_false_bb(m.in_imm[term])
            if tbb != fbb {
                let cc = m.in_sub[term]
                let a = m.in_a[term]
                let b = m.in_b[term]
                let tr = fcfg_bb_rpo(fcfg, sc, tbb)
                if tr > 0 && fcfg.pred_len[tr] == 1 {
                    ctx.dom_f_rpo.push(tr)
                    ctx.dom_f_cc.push(cc)
                    ctx.dom_f_a.push(a)
                    ctx.dom_f_b.push(b)
                }
                let fr = fcfg_bb_rpo(fcfg, sc, fbb)
                if fr > 0 && fcfg.pred_len[fr] == 1 {
                    ctx.dom_f_rpo.push(fr)
                    ctx.dom_f_cc.push(mir_cc_invert(cc))
                    ctx.dom_f_a.push(a)
                    ctx.dom_f_b.push(b)
                }
            }
        } else if term >= 0 && m.in_op[term] == MOP_BR {
            let tbb = m.in_b[term]
            let fbb = m.in_c[term]
            if tbb != fbb {
                let cond = m.in_a[term]
                let tr = fcfg_bb_rpo(fcfg, sc, tbb)
                if tr > 0 && fcfg.pred_len[tr] == 1 {
                    ctx.dom_f_rpo.push(tr)
                    ctx.dom_f_cc.push(CC_NE)
                    ctx.dom_f_a.push(cond)
                    ctx.dom_f_b.push(-2)
                }
                let fr = fcfg_bb_rpo(fcfg, sc, fbb)
                if fr > 0 && fcfg.pred_len[fr] == 1 {
                    ctx.dom_f_rpo.push(fr)
                    ctx.dom_f_cc.push(CC_EQ)
                    ctx.dom_f_a.push(cond)
                    ctx.dom_f_b.push(-2)
                }
            }
        }
        r += 1
    }

    let nf = ctx.dom_f_rpo.len()
    if nf == 0 { return 0 }

    // Upgrade CFG to dominators only when at least one edge fact exists
    mir_fcfg_ensure(m, fid, CFG_DOMINATORS, mut fcfg, mut sc)

    // Ensure scoped hash tables have low load factor
    while ctx.dom_cmp_buckets.len() < nf * 2 {
        let cl = ctx.dom_cmp_buckets.len()
        var gi: i64 = 0
        while gi < cl { ctx.dom_cmp_buckets.push(-1); gi += 1 }
    }
    while ctx.dom_bool_buckets.len() < nf * 2 {
        let cl = ctx.dom_bool_buckets.len()
        var gi: i64 = 0
        while gi < cl { ctx.dom_bool_buckets.push(-1); gi += 1 }
    }
    let cmp_bmask = ctx.dom_cmp_buckets.len() - 1
    let bool_bmask = ctx.dom_bool_buckets.len() - 1

    // Link facts per target RPO node
    opt_vec_fill(mut ctx.dom_node_head, n_rpo, -1)
    ctx.dom_f_next.clear()
    var fi: i64 = 0
    while fi < nf {
        let tr = ctx.dom_f_rpo[fi]
        ctx.dom_f_next.push(ctx.dom_node_head[tr])
        ctx.dom_node_head[tr] = fi
        fi += 1
    }

    ctx.dom_cmp_fi.clear()
    ctx.dom_cmp_bkt.clear()
    ctx.dom_cmp_prev.clear()
    ctx.dom_bool_fi.clear()
    ctx.dom_bool_bkt.clear()
    ctx.dom_bool_prev.clear()
    ctx.dom_sdiv_sx.clear()
    ctx.dom_sdiv_mask.clear()

    ctx.dom_dfs_node.clear()
    ctx.dom_dfs_ch.clear()
    ctx.dom_dfs_m_cmp.clear()
    ctx.dom_dfs_m_bool.clear()
    ctx.dom_dfs_m_sdiv.clear()
    ctx.dom_dfs_entered.clear()

    ctx.dom_dfs_node.push(0)
    ctx.dom_dfs_ch.push(0)
    ctx.dom_dfs_m_cmp.push(0)
    ctx.dom_dfs_m_bool.push(0)
    ctx.dom_dfs_m_sdiv.push(0)
    ctx.dom_dfs_entered.push(0)

    var changes: i64 = 0
    var cfg_changed = false

    while ctx.dom_dfs_node.len() > 0 {
        let top = ctx.dom_dfs_node.len() - 1
        let r_node = ctx.dom_dfs_node[top]

        if ctx.dom_dfs_entered[top] == 0 {
            ctx.dom_dfs_entered[top] = 1
            ctx.dom_dfs_m_cmp[top] = ctx.dom_cmp_fi.len()
            ctx.dom_dfs_m_bool[top] = ctx.dom_bool_fi.len()
            ctx.dom_dfs_m_sdiv[top] = ctx.dom_sdiv_sx.len()

            // Push all facts introduced on entry to `r_node`
            var nfi = ctx.dom_node_head[r_node]
            while nfi >= 0 {
                let fa = ctx.dom_f_a[nfi]
                let fb = ctx.dom_f_b[nfi]
                if fb == -2 {
                    let bh = dom_bool_hash(fa) & bool_bmask
                    let bidx = ctx.dom_bool_fi.len()
                    ctx.dom_bool_fi.push(nfi)
                    ctx.dom_bool_bkt.push(bh)
                    ctx.dom_bool_prev.push(ctx.dom_bool_buckets[bh])
                    ctx.dom_bool_buckets[bh] = bidx
                } else {
                    let ch = dom_pair_hash(m, fa, fb) & cmp_bmask
                    let cidx = ctx.dom_cmp_fi.len()
                    ctx.dom_cmp_fi.push(nfi)
                    ctx.dom_cmp_bkt.push(ch)
                    ctx.dom_cmp_prev.push(ctx.dom_cmp_buckets[ch])
                    ctx.dom_cmp_buckets[ch] = cidx

                    if fb >= 0 && ctx.dom_f_cc[nfi] == CC_EQ && mir_is_const_i64(m, fb) &&
                       mir_const_i64_val(m, fb) == 0 && fa >= 0 && m.vreg_def[fa] >= 0
                    {
                        let dfa = m.vreg_def[fa]
                        if m.in_dead[dfa] == 0 && m.in_op[dfa] == MOP_AND && mir_is_const_i64(m, m.in_b[dfa]) {
                            ctx.dom_sdiv_sx.push(m.in_a[dfa])
                            ctx.dom_sdiv_mask.push(mir_const_i64_val(m, m.in_b[dfa]))
                        }
                    }
                }
                nfi = ctx.dom_f_next[nfi]
            }

            let has_cmp = ctx.dom_cmp_fi.len() > 0
            let has_bool = ctx.dom_bool_fi.len() > 0
            let has_sdiv = ctx.dom_sdiv_sx.len() > 0

            if has_cmp || has_bool {
                let bb = fcfg.rpo[r_node]
                var iid = m.bb_first[bb]
                while iid >= 0 {
                    let nxt = m.in_next[iid]
                    let op = m.in_op[iid]
                    if op == MOP_SDIV && has_sdiv &&
                       (m.in_ty[iid] == MT_I64 || m.in_ty[iid] == MT_PTR) &&
                       mir_is_const_i64(m, m.in_b[iid])
                    {
                        let dval = mir_const_i64_val(m, m.in_b[iid])
                        if dval >= 2 && mir_is_pow2_u64(dval) {
                            let sx = m.in_a[iid]
                            let need_mask = dval - 1
                            var proved = false
                            var si: i64 = 0
                            let ns = ctx.dom_sdiv_sx.len()
                            while si < ns {
                                if ctx.dom_sdiv_sx[si] == sx && (ctx.dom_sdiv_mask[si] & need_mask) == need_mask {
                                    proved = true
                                    break
                                }
                                si += 1
                            }
                            if proved {
                                let k = bits.ctz(dval)
                                let kv = ic_emit_const_i64_before(mut m, iid, MT_I64, k)
                                m.in_op[iid] = MOP_ASHR
                                m.in_b[iid] = kv
                                changes += 1
                            }
                        }
                    } else if op == MOP_ICMP && has_cmp {
                        let cc = m.in_sub[iid]
                        let a = m.in_a[iid]
                        let b = m.in_b[iid]
                        let ch = dom_pair_hash(m, a, b) & cmp_bmask
                        var cur = ctx.dom_cmp_buckets[ch]
                        while cur >= 0 {
                            let idx = ctx.dom_cmp_fi[cur]
                            let res = dom_fact_implies(m, ctx.dom_f_cc[idx], ctx.dom_f_a[idx], ctx.dom_f_b[idx], cc, a, b)
                            if res >= 0 {
                                ic_to_const_i64(mut m, iid, res)
                                changes += 1
                                break
                            }
                            cur = ctx.dom_cmp_prev[cur]
                        }
                    } else if op == MOP_BR_ICMP && has_cmp {
                        let cc = m.in_sub[iid]
                        let a = m.in_a[iid]
                        let b = m.in_b[iid]
                        let tbb = mir_unpack_true_bb(m.in_imm[iid])
                        let fbb = mir_unpack_false_bb(m.in_imm[iid])
                        let ch = dom_pair_hash(m, a, b) & cmp_bmask
                        var cur = ctx.dom_cmp_buckets[ch]
                        while cur >= 0 {
                            let idx = ctx.dom_cmp_fi[cur]
                            let res = dom_fact_implies(m, ctx.dom_f_cc[idx], ctx.dom_f_a[idx], ctx.dom_f_b[idx], cc, a, b)
                            if res >= 0 {
                                mir_set_term_jmp(mut m, iid, if res != 0 { tbb } else { fbb })
                                cfg_changed = true
                                changes += 1
                                break
                            }
                            cur = ctx.dom_cmp_prev[cur]
                        }
                    } else if op == MOP_BR && has_bool {
                        let cond = m.in_a[iid]
                        let tbb = m.in_b[iid]
                        let fbb = m.in_c[iid]
                        let bh = dom_bool_hash(cond) & bool_bmask
                        var cur = ctx.dom_bool_buckets[bh]
                        while cur >= 0 {
                            let idx = ctx.dom_bool_fi[cur]
                            if ctx.dom_f_a[idx] == cond {
                                mir_set_term_jmp(mut m, iid, if ctx.dom_f_cc[idx] == CC_NE { tbb } else { fbb })
                                cfg_changed = true
                                changes += 1
                                break
                            }
                            cur = ctx.dom_bool_prev[cur]
                        }
                    }
                    iid = nxt
                }
            }
        }

        let ci = ctx.dom_dfs_ch[top]
        if ci < fcfg.dom_len[r_node] {
            ctx.dom_dfs_ch[top] = ci + 1
            let child_r = fcfg.dom_ch[fcfg.dom_start[r_node] + ci]
            ctx.dom_dfs_node.push(child_r)
            ctx.dom_dfs_ch.push(0)
            ctx.dom_dfs_m_cmp.push(0)
            ctx.dom_dfs_m_bool.push(0)
            ctx.dom_dfs_m_sdiv.push(0)
            ctx.dom_dfs_entered.push(0)
        } else {
            let mc = ctx.dom_dfs_m_cmp[top]
            while ctx.dom_cmp_fi.len() > mc {
                let idx = ctx.dom_cmp_fi.len() - 1
                let bkt = ctx.dom_cmp_bkt[idx]
                ctx.dom_cmp_buckets[bkt] = ctx.dom_cmp_prev[idx]
                let _ = ctx.dom_cmp_fi.pop()
                let _ = ctx.dom_cmp_bkt.pop()
                let _ = ctx.dom_cmp_prev.pop()
            }
            let mb = ctx.dom_dfs_m_bool[top]
            while ctx.dom_bool_fi.len() > mb {
                let idx = ctx.dom_bool_fi.len() - 1
                let bkt = ctx.dom_bool_bkt[idx]
                ctx.dom_bool_buckets[bkt] = ctx.dom_bool_prev[idx]
                let _ = ctx.dom_bool_fi.pop()
                let _ = ctx.dom_bool_bkt.pop()
                let _ = ctx.dom_bool_prev.pop()
            }
            let ms = ctx.dom_dfs_m_sdiv[top]
            while ctx.dom_sdiv_sx.len() > ms {
                let _ = ctx.dom_sdiv_sx.pop()
                let _ = ctx.dom_sdiv_mask.pop()
            }
            let _ = ctx.dom_dfs_node.pop()
            let _ = ctx.dom_dfs_ch.pop()
            let _ = ctx.dom_dfs_m_cmp.pop()
            let _ = ctx.dom_dfs_m_bool.pop()
            let _ = ctx.dom_dfs_m_sdiv.pop()
            let _ = ctx.dom_dfs_entered.pop()
        }
    }

    if cfg_changed {
        let _ = mir_prune_dead_phi_edges_fcfg(mut m, fid, mut fcfg, mut sc)
    }
    changes
}

// ===========================================================================
// 13. Pass 12: Exact Constant Integer Division / Modulo Strength Reduction
//     (`opt_lower_const_div`)
// ===========================================================================

// Computes exact Hacker's Delight (Fig. 10-1) 64-bit signed division magic
// `(M, shift)` for positive non-power-of-2 divisor `d >= 3`.
// Writes `M` to `out[0]` and `shift` to `out[1]`.
fn compute_sdiv64_magic(d: i64, mut out: Vec[i64]) {
    let sign_bit: i64 = 1 << 63
    // rem0 = 2^63 - d fits strictly in [1 .. 2^63 - 3]
    let rem0 = bits.sub_wrap(sign_bit, d)
    let q2_0 = (rem0 / d) + 1
    let r2_0 = rem0 % d
    let anc = (sign_bit - 1) - r2_0
    let rem1 = bits.sub_wrap(sign_bit, anc)
    var q1 = (rem1 / anc) + 1
    var r1 = rem1 % anc
    var q2 = q2_0
    var r2 = r2_0
    var p: i64 = 63
    while true {
        p += 1
        q1 = q1 << 1
        r1 = r1 << 1
        if (r1 ^ sign_bit) >= (anc ^ sign_bit) {
            q1 = bits.add_wrap(q1, 1)
            r1 = bits.sub_wrap(r1, anc)
        }
        q2 = q2 << 1
        r2 = r2 << 1
        if (r2 ^ sign_bit) >= (d ^ sign_bit) {
            q2 = bits.add_wrap(q2, 1)
            r2 = bits.sub_wrap(r2, d)
        }
        let delta = bits.sub_wrap(d, r2)
        let q1_lt = (q1 ^ sign_bit) < (delta ^ sign_bit)
        if !q1_lt && !(q1 == delta && r1 == 0) {
            break
        }
    }
    out[0] = bits.add_wrap(q2, 1)
    out[1] = p - 64
}

// Emits exact `sdiv(x, d)` (`d >= 2`) before `before_iid`, returning the quotient vreg.
// When `nonneg` is true (`x >= 0` provably), skips the negative-dividend rounding fixup!
fn emit_const_sdiv_before(mut m: MirMod, before_iid: i64, ty: i64, x: i64, d: i64, nonneg: bool, mut magic_out: Vec[i64]) -> i64 {
    if mir_is_pow2_u64(d) {
        let k = bits.ctz(d)
        if nonneg {
            let ck = ic_emit_const_i64_before(mut m, before_iid, MT_I64, k)
            let q = mir_new_vreg(mut m, ty)
            let _ = mir_emit_before(mut m, before_iid, MOP_LSHR, ty, 0, q, x, ck, -1, 0)
            return q
        }
        let c63 = ic_emit_const_i64_before(mut m, before_iid, MT_I64, 63)
        var adj: i64 = -1
        if k == 1 {
            adj = mir_new_vreg(mut m, ty)
            let _ = mir_emit_before(mut m, before_iid, MOP_LSHR, ty, 0, adj, x, c63, -1, 0)
        } else {
            let sgn = mir_new_vreg(mut m, ty)
            let _ = mir_emit_before(mut m, before_iid, MOP_ASHR, ty, 0, sgn, x, c63, -1, 0)
            let csh = ic_emit_const_i64_before(mut m, before_iid, MT_I64, 64 - k)
            adj = mir_new_vreg(mut m, ty)
            let _ = mir_emit_before(mut m, before_iid, MOP_LSHR, ty, 0, adj, sgn, csh, -1, 0)
        }
        let sum = mir_new_vreg(mut m, ty)
        let _ = mir_emit_before(mut m, before_iid, MOP_ADD, ty, 0, sum, x, adj, -1, 0)
        let ck = ic_emit_const_i64_before(mut m, before_iid, MT_I64, k)
        let q = mir_new_vreg(mut m, ty)
        let _ = mir_emit_before(mut m, before_iid, MOP_ASHR, ty, 0, q, sum, ck, -1, 0)
        return q
    }

    compute_sdiv64_magic(d, mut magic_out)
    let magic = magic_out[0]
    let sh = magic_out[1]
    let cm = ic_emit_const_i64_before(mut m, before_iid, MT_I64, magic)
    var q = mir_new_vreg(mut m, ty)
    let _ = mir_emit_before(mut m, before_iid, MOP_MULHI_U, ty, 1, q, x, cm, -1, 0)
    if magic < 0 {
        let q2 = mir_new_vreg(mut m, ty)
        let _ = mir_emit_before(mut m, before_iid, MOP_ADD, ty, 0, q2, q, x, -1, 0)
        q = q2
    }
    if sh > 0 {
        let csh = ic_emit_const_i64_before(mut m, before_iid, MT_I64, sh)
        let q3 = mir_new_vreg(mut m, ty)
        let _ = mir_emit_before(mut m, before_iid, MOP_ASHR, ty, 0, q3, q, csh, -1, 0)
        q = q3
    }
    if nonneg {
        return q
    }
    let c63 = ic_emit_const_i64_before(mut m, before_iid, MT_I64, 63)
    let sgn = mir_new_vreg(mut m, ty)
    let _ = mir_emit_before(mut m, before_iid, MOP_LSHR, ty, 0, sgn, x, c63, -1, 0)
    let res = mir_new_vreg(mut m, ty)
    let _ = mir_emit_before(mut m, before_iid, MOP_ADD, ty, 0, res, q, sgn, -1, 0)
    res
}

// Conservative upper-bound range check proving `0 <= v <= 2^50` (guaranteed non-negative,
// never wraps negative through small affine arithmetic).
fn mir_known_small_nonneg(m: MirMod, v: i64, depth: i64) -> bool {
    if depth <= 0 || v < 0 || v >= m.vreg_def.len() { return false }
    let d = m.vreg_def[v]
    if d < 0 || m.in_dead[d] != 0 { return false }
    let op = m.in_op[d]
    if op == MOP_CONST_I64 {
        let c = m.in_imm[d]
        return c >= 0 && c <= 1000000000000000
    }
    if op == MOP_AND && mir_is_const_i64(m, m.in_b[d]) {
        let c = m.in_imm[m.vreg_def[m.in_b[d]]]
        return c >= 0 && c <= 1000000000000000
    }
    if op == MOP_ADD {
        return mir_known_small_nonneg(m, m.in_a[d], depth - 1) &&
               mir_known_small_nonneg(m, m.in_b[d], depth - 1)
    }
    if op == MOP_MUL {
        if mir_is_const_i64(m, m.in_b[d]) {
            let c = mir_const_i64_val(m, m.in_b[d])
            return c >= 0 && c <= 1000000 && mir_known_small_nonneg(m, m.in_a[d], depth - 1)
        }
        // `p * p` where `p` is bounded by `p * p < lim <= 10^9` (e.g. sieve outer loop)
        if m.in_a[d] == m.in_b[d] && m.in_a[d] >= 0 && m.vreg_def[m.in_a[d]] >= 0 {
            let dp = m.vreg_def[m.in_a[d]]
            if m.in_dead[dp] == 0 && m.in_op[dp] == MOP_PHI {
                let pbb = m.in_bb[dp]
                let pterm = m.bb_last[pbb]
                if pterm >= 0 && m.in_op[pterm] == MOP_BR_ICMP &&
                   (m.in_sub[pterm] == CC_SLT || m.in_sub[pterm] == CC_SLE) &&
                   m.in_a[pterm] == v && mir_is_const_i64(m, m.in_b[pterm])
                {
                    let lim = mir_const_i64_val(m, m.in_b[pterm])
                    if lim >= 0 && lim <= 1000000000 && mir_known_small_nonneg(m, m.in_a[d], depth - 1) {
                        return true
                    }
                }
            }
        }
        return false
    }
    if op == MOP_PHI && m.in_aux_len[d] == 2 {
        // Bounded ascending loop IV: `phi [pre: init >= 0, latch: phi + step]`
        // where header ends in `br_icmp slt/sle phi, lim` (or `phi*phi, lim`) with `lim <= 10^9`!
        let bb = m.in_bb[d]
        let term = m.bb_last[bb]
        if term >= 0 && m.in_op[term] == MOP_BR_ICMP &&
           (m.in_sub[term] == CC_SLT || m.in_sub[term] == CC_SLE) &&
           mir_is_const_i64(m, m.in_b[term])
        {
            let cmp_a = m.in_a[term]
            var cmp_matches = cmp_a == v
            if !cmp_matches && cmp_a >= 0 && m.vreg_def[cmp_a] >= 0 {
                let dc = m.vreg_def[cmp_a]
                if m.in_dead[dc] == 0 && m.in_op[dc] == MOP_MUL &&
                   m.in_a[dc] == v && m.in_b[dc] == v
                {
                    cmp_matches = true
                }
            }
            let lim = mir_const_i64_val(m, m.in_b[term])
            if cmp_matches && lim >= 0 && lim <= 1000000000 {
                let st = m.in_aux_start[d]
                let v0 = m.aux_b[st]
                let v1 = m.aux_b[st + 1]
                // Check one entry is small nonneg init, other is `v + small_nonneg_step`
                var ok0 = false
                var ok1 = false
                if v0 >= 0 && m.vreg_def[v0] >= 0 && m.in_op[m.vreg_def[v0]] == MOP_ADD {
                    let d0 = m.vreg_def[v0]
                    var step0: i64 = -1
                    if m.in_a[d0] == v { step0 = m.in_b[d0] }
                    else if m.in_b[d0] == v { step0 = m.in_a[d0] }
                    if step0 >= 0 && mir_known_small_nonneg(m, step0, depth - 1) &&
                       mir_known_small_nonneg(m, v1, depth - 1)
                    {
                        ok0 = true
                    }
                }
                if v1 >= 0 && m.vreg_def[v1] >= 0 && m.in_op[m.vreg_def[v1]] == MOP_ADD {
                    let d1 = m.vreg_def[v1]
                    var step1: i64 = -1
                    if m.in_a[d1] == v { step1 = m.in_b[d1] }
                    else if m.in_b[d1] == v { step1 = m.in_a[d1] }
                    if step1 >= 0 && mir_known_small_nonneg(m, step1, depth - 1) &&
                       mir_known_small_nonneg(m, v0, depth - 1)
                    {
                        ok1 = true
                    }
                }
                if ok0 || ok1 { return true }
            }
        }
    }
    false
}

// Returns true if `v` is provably an even 64-bit integer (LSB == 0),
// e.g. `x * (x + 1)` or `x * (x - 1)` or `x << k` (k >= 1).
fn mir_is_even_i64(m: MirMod, v: i64) -> bool {
    if v < 0 || v >= m.vreg_def.len() { return false }
    let d = m.vreg_def[v]
    if d < 0 || m.in_dead[d] != 0 { return false }
    let op = m.in_op[d]
    if op == MOP_SHL && mir_is_const_i64(m, m.in_b[d]) {
        let s = mir_const_i64_val(m, m.in_b[d])
        return s >= 1 && s < 64
    }
    if op == MOP_MUL {
        let a = m.in_a[d]
        let b = m.in_b[d]
        if mir_is_const_i64(m, a) && (mir_const_i64_val(m, a) & 1) == 0 { return true }
        if mir_is_const_i64(m, b) && (mir_const_i64_val(m, b) & 1) == 0 { return true }
        // Check consecutive product `t * (t +/- 1)` or `(t +/- 1) * t`
        if b >= 0 && m.vreg_def[b] >= 0 {
            let db = m.vreg_def[b]
            if m.in_dead[db] == 0 && (m.in_op[db] == MOP_ADD || m.in_op[db] == MOP_SUB) {
                if m.in_a[db] == a && mir_is_const_i64(m, m.in_b[db]) && (mir_const_i64_val(m, m.in_b[db]) & 1) == 1 {
                    return true
                }
                if m.in_op[db] == MOP_ADD && m.in_b[db] == a && mir_is_const_i64(m, m.in_a[db]) &&
                   (mir_const_i64_val(m, m.in_a[db]) & 1) == 1
                {
                    return true
                }
            }
        }
        if a >= 0 && m.vreg_def[a] >= 0 {
            let da = m.vreg_def[a]
            if m.in_dead[da] == 0 && (m.in_op[da] == MOP_ADD || m.in_op[da] == MOP_SUB) {
                if m.in_a[da] == b && mir_is_const_i64(m, m.in_b[da]) && (mir_const_i64_val(m, m.in_b[da]) & 1) == 1 {
                    return true
                }
                if m.in_op[da] == MOP_ADD && m.in_b[da] == b && mir_is_const_i64(m, m.in_a[da]) &&
                   (mir_const_i64_val(m, m.in_a[da]) & 1) == 1
                {
                    return true
                }
            }
        }
    }
    false
}

/// Strength-reduces constant-divisor `SDIV` / `SREM` (`d >= 2`) into branchless
/// shifts (for powers of 2) or exact Granlund-Montgomery signed multiply-high
/// (`MOP_MULHI_U` with `sub=1`). Eliminates 30-cycle `idiv` traps and lets GVN/LICM
/// hoist the magic constant out of loops!
pub fn opt_lower_const_div(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var sc = mir_scratch_new(m.bb_first.len(), m.vreg_ty.len())
    var fcfg = mir_fcfg_new()
    opt_lower_const_div_fast(mut m, fid, mut fcfg, mut sc)
}

fn opt_lower_const_div_fast(mut m: MirMod, fid: i64, mut fcfg: MirFastCfg, mut sc: MirScratch) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var changes: i64 = 0
    var made_copy = false
    var magic_out = Vec[i64].zeroed(2)

    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
    var ri: i64 = 0
    while ri < fcfg.n_rpo {
        let bb = fcfg.rpo[ri]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            let nxt = m.in_next[iid]
            let op = m.in_op[iid]
            let ty = m.in_ty[iid]
            if (op == MOP_SDIV || op == MOP_SREM) && (ty == MT_I64 || ty == MT_PTR) &&
               mir_is_const_i64(m, m.in_b[iid])
            {
                let d = mir_const_i64_val(m, m.in_b[iid])
                if d >= 2 {
                    let x = m.in_a[iid]
                    if d == 2 && mir_is_even_i64(m, x) {
                        if op == MOP_SDIV {
                            let c1 = ic_emit_const_i64_before(mut m, iid, MT_I64, 1)
                            m.in_op[iid] = MOP_ASHR
                            m.in_sub[iid] = 0
                            m.in_b[iid] = c1
                        } else {
                            ic_to_const_i64(mut m, iid, 0)
                        }
                        changes += 1
                        iid = nxt
                        continue
                    }
                    let nonneg = mir_known_small_nonneg(m, x, 4)
                    let q = emit_const_sdiv_before(mut m, iid, ty, x, d, nonneg, mut magic_out)
                    if op == MOP_SDIV {
                        ic_to_copy(mut m, iid, q)
                        made_copy = true
                    } else {
                        var prod: i64 = -1
                        if mir_is_pow2_u64(d) {
                            let ck = ic_emit_const_i64_before(mut m, iid, MT_I64, bits.ctz(d))
                            prod = mir_new_vreg(mut m, ty)
                            let _ = mir_emit_before(mut m, iid, MOP_SHL, ty, 0, prod, q, ck, -1, 0)
                        } else {
                            let cd = ic_emit_const_i64_before(mut m, iid, ty, d)
                            prod = mir_new_vreg(mut m, ty)
                            let _ = mir_emit_before(mut m, iid, MOP_MUL, ty, 0, prod, q, cd, -1, 0)
                        }
                        m.in_op[iid] = MOP_SUB
                        m.in_sub[iid] = 0
                        m.in_a[iid] = x
                        m.in_b[iid] = prod
                    }
                    changes += 1
                }
            }
            iid = nxt
        }
        ri += 1
    }

    if made_copy {
        let _ = opt_copy_prop_fast(mut m, fid, mut sc)
    }
    changes
}

// ===========================================================================
// 14. Pass 13: Branchless If-Conversion (`opt_if_convert`)
// ===========================================================================

fn ifc_is_cheap_pure(op: i64) -> bool {
    op == MOP_CONST_I64 || op == MOP_COPY ||
    op == MOP_ADD || op == MOP_SUB || op == MOP_MUL ||
    (op >= MOP_AND && op <= MOP_NOT) ||
    op == MOP_ROTL || op == MOP_ROTR ||
    op == MOP_LEA || op == MOP_ICMP || op == MOP_SELECT
}

// Verifies that `arm_bb` has only cheap pure non-trapping instructions (<= 4),
// no PHIs, and ends in `MOP_JMP join_bb`. Returns the non-terminator inst count or -1.
fn ifc_check_arm(m: MirMod, arm_bb: i64, join_bb: i64) -> i64 {
    let term = m.bb_last[arm_bb]
    if term < 0 || m.in_op[term] != MOP_JMP || m.in_imm[term] != join_bb { return -1 }
    var cnt: i64 = 0
    var iid = m.bb_first[arm_bb]
    while iid >= 0 && iid != term {
        let op = m.in_op[iid]
        if op == MOP_PHI || !ifc_is_cheap_pure(op) { return -1 }
        cnt += 1
        if cnt > 4 { return -1 }
        iid = m.in_next[iid]
    }
    cnt
}

/// Converts small pure diamond (`hdr -> {T, F} -> join`) and triangle
/// (`hdr -> arm -> join`, `hdr -> join`) CFGs into branchless `MOP_ICMP` +
/// `MOP_SELECT` (`cmovcc` on x86-64, `csel` on ARM64).
fn mir_traps_equiv(m: MirMod, bb1: i64, bb2: i64) -> bool {
    if !mir_bb_is_trap(m, bb1) || !mir_bb_is_trap(m, bb2) { return false }
    if bb1 == bb2 { return true }
    var i1 = m.bb_first[bb1]
    var i2 = m.bb_first[bb2]
    while i1 >= 0 && i2 >= 0 {
        let op1 = m.in_op[i1]
        if op1 != m.in_op[i2] { return false }
        if op1 == MOP_CONST_STR || op1 == MOP_CONST_I64 || op1 == MOP_TRAP {
            if m.in_imm[i1] != m.in_imm[i2] { return false }
        } else if op1 == MOP_CALL {
            if m.in_imm[i1] != m.in_imm[i2] || m.in_aux_len[i1] != m.in_aux_len[i2] { return false }
        } else if op1 != MOP_UNREACHABLE {
            return false
        }
        i1 = m.in_next[i1]
        i2 = m.in_next[i2]
    }
    i1 < 0 && i2 < 0
}

pub fn opt_if_convert(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var sc = mir_scratch_new(m.bb_first.len(), m.vreg_ty.len())
    var fcfg = mir_fcfg_new()
    opt_if_convert_fast(mut m, fid, mut fcfg, mut sc)
}

@hot
fn opt_if_convert_fast(mut m: MirMod, fid: i64, mut fcfg: MirFastCfg, mut sc: MirScratch) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var total_changes: i64 = 0

    var iter: i64 = 0
    while iter < 16 {
        iter += 1
        mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
        let n_rpo = fcfg.n_rpo
        if n_rpo <= 2 { break }

        opt_vec_fill(mut sc.tmp4, n_rpo, 0)
        var iter_conv: i64 = 0
        var did_cfg_change = false
        var has_uf = false
        var uf_ep: i64 = 0

        var r: i64 = 0
        while r < n_rpo {
            if sc.tmp4[r] != 0 { r += 1; continue }
            let hdr = fcfg.rpo[r]
            if m.bb_dead[hdr] != 0 { r += 1; continue }
            let term = m.bb_last[hdr]
            if term >= 0 {
                let top = m.in_op[term]
                var tbb: i64 = -1
                var fbb: i64 = -1
                var ok_br = false
                if top == MOP_BR_ICMP {
                    let hint = m.in_c[term]
                    if hint != MH_LIKELY && hint != MH_UNLIKELY {
                        tbb = mir_unpack_true_bb(m.in_imm[term])
                        fbb = mir_unpack_false_bb(m.in_imm[term])
                        ok_br = true
                    }
                } else if top == MOP_BR {
                    let hint = m.in_sub[term]
                    if hint == 0 {
                        tbb = m.in_b[term]
                        fbb = m.in_c[term]
                        ok_br = true
                    }
                }

                if ok_br && tbb != fbb && tbb >= 0 && fbb >= 0 && tbb != hdr && fbb != hdr {
                    let tr = fcfg_bb_rpo(fcfg, sc, tbb)
                    let fr = fcfg_bb_rpo(fcfg, sc, fbb)
                    if tr > 0 && fr > 0 && sc.tmp4[tr] == 0 && sc.tmp4[fr] == 0 &&
                       m.bb_dead[tbb] == 0 && m.bb_dead[fbb] == 0
                    {
                        var handled = false
                        // Common-arm leading load or trap-guard hoisting
                        if fcfg.pred_len[tr] == 1 && fcfg.pred_len[fr] == 1 {
                            let ti0 = m.bb_first[tbb]
                            let fi0 = m.bb_first[fbb]
                            if ti0 >= 0 && fi0 >= 0 && m.in_op[ti0] == MOP_LOAD && m.in_op[fi0] == MOP_LOAD &&
                               m.in_sub[ti0] == m.in_sub[fi0] && m.in_ty[ti0] == m.in_ty[fi0] &&
                               m.in_a[ti0] == m.in_a[fi0] && m.in_imm[ti0] == m.in_imm[fi0] &&
                               m.in_dst[ti0] >= 0 && m.in_dst[fi0] >= 0
                            {
                                let lbase = m.in_a[ti0]
                                let lb_def = if lbase >= 0 { m.vreg_def[lbase] } else { -1 }
                                if lb_def < 0 || (m.in_bb[lb_def] != tbb && m.in_bb[lb_def] != fbb) {
                                    if !has_uf {
                                        uf_ep = mir_scratch_next_vr(mut sc, m.vreg_ty.len())
                                        has_uf = true
                                    }
                                    mir_move_inst_before(mut m, ti0, term)
                                    mir_scratch_ensure_vregs(mut sc, m.vreg_ty.len())
                                    uf_merge(mut sc, uf_ep, m.in_dst[fi0], m.in_dst[ti0])
                                    mir_remove_inst(mut m, fi0)
                                    sc.tmp4[r] = 1
                                    sc.tmp4[tr] = 1
                                    sc.tmp4[fr] = 1
                                    total_changes += 1
                                    iter_conv += 1
                                    handled = true
                                }
                            }
                            if !handled && ti0 >= 0 && fi0 >= 0 && ti0 == m.bb_last[tbb] && fi0 == m.bb_last[fbb] &&
                               m.in_op[ti0] == MOP_BR_ICMP && m.in_op[fi0] == MOP_BR_ICMP &&
                               m.in_sub[ti0] == m.in_sub[fi0] &&
                               m.in_a[ti0] == m.in_a[fi0] && m.in_b[ti0] == m.in_b[fi0]
                            {
                                let tt_bb = mir_unpack_true_bb(m.in_imm[ti0])
                                let tf_bb = mir_unpack_false_bb(m.in_imm[ti0])
                                let ft_bb = mir_unpack_true_bb(m.in_imm[fi0])
                                let ff_bb = mir_unpack_false_bb(m.in_imm[fi0])
                                var trap_on_false = false
                                var t_cont: i64 = -1
                                var f_cont: i64 = -1
                                var t_trap: i64 = -1
                                var f_trap: i64 = -1
                                if mir_traps_equiv(m, tf_bb, ff_bb) {
                                    trap_on_false = true
                                    t_cont = tt_bb
                                    f_cont = ft_bb
                                    t_trap = tf_bb
                                    f_trap = ff_bb
                                } else if mir_traps_equiv(m, tt_bb, ft_bb) {
                                    trap_on_false = false
                                    t_cont = tf_bb
                                    f_cont = ff_bb
                                    t_trap = tt_bb
                                    f_trap = ft_bb
                                }
                                if t_cont >= 0 && f_cont >= 0 && t_cont != f_cont &&
                                   t_cont != hdr && f_cont != hdr && t_cont != tbb && f_cont != fbb
                                {
                                    let tcr = fcfg_bb_rpo(fcfg, sc, t_cont)
                                    let fcr = fcfg_bb_rpo(fcfg, sc, f_cont)
                                    let ttr = fcfg_bb_rpo(fcfg, sc, t_trap)
                                    let ftr = fcfg_bb_rpo(fcfg, sc, f_trap)
                                    let t_no_phi = m.bb_first[t_cont] < 0 || m.in_op[m.bb_first[t_cont]] != MOP_PHI
                                    let f_no_phi = m.bb_first[f_cont] < 0 || m.in_op[m.bb_first[f_cont]] != MOP_PHI
                                    if tcr > 0 && fcr > 0 && fcfg.pred_len[tcr] == 1 && fcfg.pred_len[fcr] == 1 &&
                                       sc.tmp4[tcr] == 0 && sc.tmp4[fcr] == 0 &&
                                       (ttr < 0 || sc.tmp4[ttr] == 0) && (ftr < 0 || sc.tmp4[ftr] == 0) &&
                                       t_no_phi && f_no_phi
                                    {
                                        let br_bb = mir_add_bb(mut m, fid)
                                        m.bb_loop_depth[br_bb] = m.bb_loop_depth[hdr]
                                        if top == MOP_BR_ICMP {
                                            let _ = mir_emit(
                                                mut m, br_bb, MOP_BR_ICMP, MT_VOID,
                                                m.in_sub[term], -1, m.in_a[term], m.in_b[term],
                                                m.in_c[term], mir_pack_bb_pair(t_cont, f_cont)
                                            )
                                        } else {
                                            let _ = mir_emit(
                                                mut m, br_bb, MOP_BR, MT_VOID,
                                                m.in_sub[term], -1, m.in_a[term], t_cont, f_cont, 0
                                            )
                                        }
                                        m.in_op[term] = MOP_BR_ICMP
                                        m.in_sub[term] = m.in_sub[ti0]
                                        m.in_a[term] = m.in_a[ti0]
                                        m.in_b[term] = m.in_b[ti0]
                                        m.in_c[term] = m.in_c[ti0]
                                        m.in_imm[term] = if trap_on_false {
                                            mir_pack_bb_pair(br_bb, t_trap)
                                        } else {
                                            mir_pack_bb_pair(t_trap, br_bb)
                                        }
                                        mir_mark_bb_dead(mut m, tbb)
                                        mir_mark_bb_dead(mut m, fbb)
                                        if f_trap != t_trap && ftr > 0 && fcfg.pred_len[ftr] == 1 {
                                            mir_mark_bb_dead(mut m, f_trap)
                                        }
                                        sc.tmp4[r] = 1
                                        sc.tmp4[tr] = 1
                                        sc.tmp4[fr] = 1
                                        sc.tmp4[tcr] = 1
                                        sc.tmp4[fcr] = 1
                                        if ttr >= 0 { sc.tmp4[ttr] = 1 }
                                        if ftr >= 0 { sc.tmp4[ftr] = 1 }
                                        did_cfg_change = true
                                        total_changes += 1
                                        iter_conv += 1
                                        handled = true
                                    }
                                }
                            }
                        }

                        if !handled {
                            var join: i64 = -1
                            var t_is_arm = false
                            var f_is_arm = false

                            if fcfg.pred_len[tr] == 1 && fcfg.pred_len[fr] == 1 {
                                let tt = m.bb_last[tbb]
                                let ft = m.bb_last[fbb]
                                if tt >= 0 && ft >= 0 && m.in_op[tt] == MOP_JMP && m.in_op[ft] == MOP_JMP &&
                                   m.in_imm[tt] == m.in_imm[ft]
                                {
                                    join = m.in_imm[tt]
                                    t_is_arm = true
                                    f_is_arm = true
                                }
                            }
                            if join < 0 && fcfg.pred_len[tr] == 1 && fcfg.pred_len[fr] == 2 {
                                let tt = m.bb_last[tbb]
                                if tt >= 0 && m.in_op[tt] == MOP_JMP && m.in_imm[tt] == fbb {
                                    join = fbb
                                    t_is_arm = true
                                }
                            }
                            if join < 0 && fcfg.pred_len[fr] == 1 && fcfg.pred_len[tr] == 2 {
                                let ft = m.bb_last[fbb]
                                if ft >= 0 && m.in_op[ft] == MOP_JMP && m.in_imm[ft] == tbb {
                                    join = tbb
                                    f_is_arm = true
                                }
                            }

                            if join >= 0 && join != hdr {
                                let jr = fcfg_bb_rpo(fcfg, sc, join)
                                if jr > 0 && fcfg.pred_len[jr] == 2 && sc.tmp4[jr] == 0 && m.bb_dead[join] == 0 {
                                    if t_is_arm && f_is_arm {
                                        var st_t: i64 = -1
                                        var t_ok = true
                                        var t_pure: i64 = 0
                                        var ti = m.bb_first[tbb]
                                        let tt = m.bb_last[tbb]
                                        while ti >= 0 && ti != tt {
                                            let op = m.in_op[ti]
                                            if op == MOP_STORE || op == MOP_STORE_IDX {
                                                if st_t >= 0 { t_ok = false; break }
                                                st_t = ti
                                            } else if op == MOP_PHI || !ifc_is_cheap_pure(op) {
                                                t_ok = false; break
                                            } else {
                                                t_pure += 1
                                                if t_pure > 4 { t_ok = false; break }
                                            }
                                            ti = m.in_next[ti]
                                        }
                                        var st_f: i64 = -1
                                        var f_ok = t_ok && st_t >= 0
                                        var f_pure: i64 = 0
                                        var fi = m.bb_first[fbb]
                                        let ft = m.bb_last[fbb]
                                        while f_ok && fi >= 0 && fi != ft {
                                            let op = m.in_op[fi]
                                            if op == MOP_STORE || op == MOP_STORE_IDX {
                                                if st_f >= 0 { f_ok = false; break }
                                                st_f = fi
                                            } else if op == MOP_PHI || !ifc_is_cheap_pure(op) {
                                                f_ok = false; break
                                            } else {
                                                f_pure += 1
                                                if f_pure > 4 { f_ok = false; break }
                                            }
                                            fi = m.in_next[fi]
                                        }
                                        if f_ok && st_f >= 0 &&
                                           m.in_op[st_t] == m.in_op[st_f] &&
                                           m.in_sub[st_t] == m.in_sub[st_f] &&
                                           m.in_imm[st_t] == m.in_imm[st_f] &&
                                           m.in_a[st_t] == m.in_a[st_f] &&
                                           (m.in_op[st_t] == MOP_STORE || m.in_b[st_t] == m.in_b[st_f])
                                        {
                                            let sop = m.in_op[st_t]
                                            let val_t = if sop == MOP_STORE { m.in_b[st_t] } else { m.in_c[st_t] }
                                            let val_f = if sop == MOP_STORE { m.in_b[st_f] } else { m.in_c[st_f] }
                                            let a_def = if m.in_a[st_t] >= 0 { m.vreg_def[m.in_a[st_t]] } else { -1 }
                                            let b_def = if sop == MOP_STORE_IDX && m.in_b[st_t] >= 0 { m.vreg_def[m.in_b[st_t]] } else { -1 }
                                            let addr_out =
                                                (a_def < 0 || (m.in_bb[a_def] != tbb && m.in_bb[a_def] != fbb)) &&
                                                (b_def < 0 || (m.in_bb[b_def] != tbb && m.in_bb[b_def] != fbb))
                                            let vty_t = if val_t >= 0 { m.vreg_ty[val_t] } else { -1 }
                                            let vty_f = if val_f >= 0 { m.vreg_ty[val_f] } else { -1 }
                                            let val_gpr = (vty_t == MT_I64 || vty_t == MT_PTR || vty_t == MT_BOOL) &&
                                                          types_copy_compat(vty_t, vty_f)
                                            var existing_phis: i64 = 0
                                            var epi = m.bb_first[join]
                                            while epi >= 0 && m.in_op[epi] == MOP_PHI {
                                                existing_phis += 1
                                                epi = m.in_next[epi]
                                            }
                                            if addr_out && val_gpr && existing_phis <= 3 {
                                                let sv_phi = mir_new_vreg(mut m, vty_t)
                                                var sp_bbs = Vec[i64].with_capacity(2)
                                                var sp_vals = Vec[i64].with_capacity(2)
                                                sp_bbs.push(tbb); sp_bbs.push(fbb)
                                                sp_vals.push(val_t); sp_vals.push(val_f)
                                                let _ = mir_emit_phi(mut m, join, vty_t, sv_phi, sp_bbs, sp_vals)
                                                let first_np = mir_first_non_phi(m, join)
                                                if sop == MOP_STORE {
                                                    let _ = mir_emit_before(
                                                        mut m, first_np, MOP_STORE, MT_VOID,
                                                        m.in_sub[st_t], -1, m.in_a[st_t], sv_phi, -1, m.in_imm[st_t]
                                                    )
                                                } else {
                                                    let _ = mir_emit_before(
                                                        mut m, first_np, MOP_STORE_IDX, MT_VOID,
                                                        m.in_sub[st_t], -1, m.in_a[st_t], m.in_b[st_t], sv_phi, m.in_imm[st_t]
                                                    )
                                                }
                                                mir_remove_inst(mut m, st_t)
                                                mir_remove_inst(mut m, st_f)
                                            }
                                        }
                                    }

                                    let t_cnt = if t_is_arm { ifc_check_arm(m, tbb, join) } else { 0 }
                                    let f_cnt = if f_is_arm { ifc_check_arm(m, fbb, join) } else { 0 }
                                    if t_cnt >= 0 && f_cnt >= 0 && t_cnt + f_cnt <= 6 {
                                        var phi_cnt: i64 = 0
                                        var phis_ok = true
                                        var piid = m.bb_first[join]
                                        while piid >= 0 && m.in_op[piid] == MOP_PHI {
                                            let pty = m.in_ty[piid]
                                            if pty != MT_I64 && pty != MT_PTR && pty != MT_BOOL {
                                                phis_ok = false
                                                break
                                            }
                                            let tp = if t_is_arm { tbb } else { hdr }
                                            let fp = if f_is_arm { fbb } else { hdr }
                                            if phi_find_val(m, piid, tp) < 0 || phi_find_val(m, piid, fp) < 0 {
                                                phis_ok = false
                                                break
                                            }
                                            phi_cnt += 1
                                            if phi_cnt > 4 { phis_ok = false; break }
                                            piid = m.in_next[piid]
                                        }

                                        if phis_ok && phi_cnt >= 1 {
                                            if !has_uf {
                                                uf_ep = mir_scratch_next_vr(mut sc, m.vreg_ty.len())
                                                has_uf = true
                                            }
                                            if t_is_arm {
                                                let tt = m.bb_last[tbb]
                                                var cur = m.bb_first[tbb]
                                                while cur >= 0 && cur != tt {
                                                    let nxt = m.in_next[cur]
                                                    mir_move_inst_before(mut m, cur, term)
                                                    cur = nxt
                                                }
                                            }
                                            if f_is_arm {
                                                let ft = m.bb_last[fbb]
                                                var cur = m.bb_first[fbb]
                                                while cur >= 0 && cur != ft {
                                                    let nxt = m.in_next[cur]
                                                    mir_move_inst_before(mut m, cur, term)
                                                    cur = nxt
                                                }
                                            }

                                            var cond_v: i64 = -1
                                            if top == MOP_BR_ICMP {
                                                cond_v = mir_new_vreg(mut m, MT_BOOL)
                                                let _ = mir_emit_before(
                                                    mut m, term, MOP_ICMP, MT_BOOL,
                                                    m.in_sub[term], cond_v, m.in_a[term], m.in_b[term], -1, 0
                                                )
                                            } else {
                                                cond_v = m.in_a[term]
                                            }

                                            let tp = if t_is_arm { tbb } else { hdr }
                                            let fp = if f_is_arm { fbb } else { hdr }
                                            piid = m.bb_first[join]
                                            while piid >= 0 && m.in_op[piid] == MOP_PHI {
                                                let pnxt = m.in_next[piid]
                                                let dst = m.in_dst[piid]
                                                let pty = m.in_ty[piid]
                                                let tv = phi_find_val(m, piid, tp)
                                                let fv = phi_find_val(m, piid, fp)
                                                let sv = mir_new_vreg(mut m, pty)
                                                let _ = mir_emit_before(
                                                    mut m, term, MOP_SELECT, pty, 0, sv, cond_v, tv, fv, 0
                                                )
                                                if dst >= 0 {
                                                    mir_scratch_ensure_vregs(mut sc, m.vreg_ty.len())
                                                    uf_merge(mut sc, uf_ep, dst, sv)
                                                }
                                                mir_remove_inst(mut m, piid)
                                                piid = pnxt
                                            }

                                            mir_set_term_jmp(mut m, term, join)
                                            if t_is_arm { mir_mark_bb_dead(mut m, tbb) }
                                            if f_is_arm { mir_mark_bb_dead(mut m, fbb) }

                                            sc.tmp4[r] = 1
                                            sc.tmp4[tr] = 1
                                            sc.tmp4[fr] = 1
                                            sc.tmp4[jr] = 1
                                            did_cfg_change = true
                                            total_changes += 1
                                            iter_conv += 1
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            r += 1
        }

        if iter_conv == 0 { break }
        if has_uf {
            mir_apply_uf(mut m, fid, mut sc, uf_ep)
        }
        if did_cfg_change {
            mir_fcfg_invalidate(mut fcfg)
            let _ = opt_cfg_simplify_fast(mut m, fid, mut fcfg, mut sc, false)
        }
    }

    total_changes
}

// ===========================================================================
// 15. Pass 14: Intra-Block Alloca Store-to-Load Forwarding (`opt_alloca_fwd`)
// ===========================================================================

/// Redundant Load Elimination & Store-to-Load Forwarding (`opt_alloca_fwd`):
///   1. Deduplicates identical `MOP_LOAD [base + disp]` and forwards `MOP_STORE [base + disp]`
///      within every basic block AND across clean single-predecessor dominator edges.
///   2. Forwards dominating `MOP_STORE [alloca + disp]` across loop-free/post-loop boundaries
///      for non-escaping `MOP_ALLOCA`s when every other write to that slot is strictly dominated
///      by the load block (with `bb_loop_depth == 0`).
// Returns true if `callee` has no observable memory writes on normal return
// (either noreturn, or contains no stores/atomics/syscalls/writing calls) and,
// at depth 0, returns a non-pointer/non-i64 type so arguments cannot escape.
fn mir_fn_is_readonly_nonptr(m: MirMod, callee: i64, depth: i64) -> bool {
    if callee < 0 || callee >= m.fn_entry_bb.len() || m.fn_entry_bb[callee] < 0 { return false }
    if depth == 0 {
        let rty = m.fn_ret_ty[callee]
        if rty == MT_PTR || rty == MT_I64 { return false }
    }
    var has_ret = false
    var bb = m.fn_bb_first[callee]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            let term = m.bb_last[bb]
            if term >= 0 && (m.in_op[term] == MOP_RET || m.in_op[term] == MOP_TAILCALL || m.in_op[term] == MOP_TAILCALL_IND) {
                has_ret = true
                break
            }
        }
        bb = m.bb_fn_next[bb]
    }
    if !has_ret { return true }
    bb = m.fn_bb_first[callee]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                if op == MOP_CALL || op == MOP_TAILCALL {
                    let tgt = m.in_imm[iid]
                    if depth >= 2 || tgt == callee || !mir_fn_is_readonly_nonptr(m, tgt, depth + 1) {
                        return false
                    }
                } else if licm_writes_memory(op) {
                    return false
                }
                iid = m.in_next[iid]
            }
        }
        bb = m.bb_fn_next[bb]
    }
    true
}

fn mir_fn_is_drop_buf(m: MirMod, callee: i64) -> bool {
    if callee < 0 || callee >= m.fn_names.len() { return false }
    str.ends_with(m.fn_names.get(callee), "grace_bytes_drop_buf")
}

fn mark_cfg_reachable(m: MirMod, cfg: MirCfg, start_r: i64, mut visited: Vec[i64]) {
    var stack = Vec[i64].with_capacity(16)
    if start_r >= 0 && start_r < cfg.n_rpo && visited[start_r] == 0 {
        visited[start_r] = 1
        stack.push(start_r)
    }
    while stack.len() > 0 {
        let cur = stack.pop()
        let term = m.bb_last[cfg.rpo[cur]]
        if term >= 0 {
            let top = m.in_op[term]
            if top == MOP_JMP {
                let sr = cfg.bb_to_rpo.get_or(m.in_imm[term], -1)
                if sr >= 0 && visited[sr] == 0 { visited[sr] = 1; stack.push(sr) }
            } else if top == MOP_BR {
                let tr = cfg.bb_to_rpo.get_or(m.in_b[term], -1)
                let fr = cfg.bb_to_rpo.get_or(m.in_c[term], -1)
                if tr >= 0 && visited[tr] == 0 { visited[tr] = 1; stack.push(tr) }
                if fr >= 0 && visited[fr] == 0 { visited[fr] = 1; stack.push(fr) }
            } else if top == MOP_BR_ICMP {
                let tr = cfg.bb_to_rpo.get_or(mir_unpack_true_bb(m.in_imm[term]), -1)
                let fr = cfg.bb_to_rpo.get_or(mir_unpack_false_bb(m.in_imm[term]), -1)
                if tr >= 0 && visited[tr] == 0 { visited[tr] = 1; stack.push(tr) }
                if fr >= 0 && visited[fr] == 0 { visited[fr] = 1; stack.push(fr) }
            }
        }
    }
}

fn fn_is_ro_cached(m: MirMod, callee: i64, depth: i64, mut ctx: OptCtx) -> bool {
    if callee < 0 || callee >= m.fn_entry_bb.len() || m.fn_entry_bb[callee] < 0 { return false }
    if depth == 0 {
        let c = ctx.ro_d0[callee]
        if c != 0 { return c == 2 }
        let rty = m.fn_ret_ty[callee]
        if rty == MT_PTR || rty == MT_I64 {
            ctx.ro_d0[callee] = 1
            return false
        }
    } else if depth == 1 {
        let c = ctx.ro_d1[callee]
        if c != 0 { return c == 2 }
    } else {
        let c = ctx.ro_d2[callee]
        if c != 0 { return c == 2 }
    }

    var ok = true
    var has_ret = false
    var bb = m.fn_bb_first[callee]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            let term = m.bb_last[bb]
            if term >= 0 && (m.in_op[term] == MOP_RET || m.in_op[term] == MOP_TAILCALL || m.in_op[term] == MOP_TAILCALL_IND) {
                has_ret = true
                break
            }
        }
        bb = m.bb_fn_next[bb]
    }
    if has_ret {
        bb = m.fn_bb_first[callee]
        while bb >= 0 && ok {
            if m.bb_dead[bb] == 0 {
                var iid = m.bb_first[bb]
                while iid >= 0 {
                    let op = m.in_op[iid]
                    if op == MOP_CALL || op == MOP_TAILCALL {
                        let tgt = m.in_imm[iid]
                        if depth >= 2 || tgt == callee || !fn_is_ro_cached(m, tgt, depth + 1, mut ctx) {
                            ok = false
                            break
                        }
                    } else if licm_writes_memory(op) {
                        ok = false
                        break
                    }
                    iid = m.in_next[iid]
                }
            }
            bb = m.bb_fn_next[bb]
        }
    }

    let tag: u8 = if ok { 2 } else { 1 }
    if depth == 0 { ctx.ro_d0[callee] = tag }
    else if depth == 1 { ctx.ro_d1[callee] = tag }
    else { ctx.ro_d2[callee] = tag }
    ok
}

fn mark_fcfg_reachable(m: MirMod, fcfg: MirFastCfg, sc: MirScratch, start_r: i64, mut visited: Vec[i64]) {
    var stack = Vec[i64].with_capacity(16)
    if start_r >= 0 && start_r < fcfg.n_rpo && visited[start_r] == 0 {
        visited[start_r] = 1
        stack.push(start_r)
    }
    while stack.len() > 0 {
        let cur = stack.pop()
        let ss = fcfg.succ_start[cur]
        let sl = fcfg.succ_len[cur]
        var k: i64 = 0
        while k < sl {
            let sr = fcfg.succs[ss + k]
            if visited[sr] == 0 {
                visited[sr] = 1
                stack.push(sr)
            }
            k += 1
        }
    }
    let _ = m
    let _ = sc
}

pub fn opt_alloca_fwd(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var sc = mir_scratch_new(m.bb_first.len(), m.vreg_ty.len())
    var fcfg = mir_fcfg_new()
    var ctx = opt_ctx_new(m, 64, 64)
    opt_alloca_fwd_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
}

@hot
fn opt_alloca_fwd_fast(mut m: MirMod, fid: i64, mut fcfg: MirFastCfg, mut sc: MirScratch, mut ctx: OptCtx) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var changes: i64 = 0
    var made_copy = false
    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
    let n_rpo = fcfg.n_rpo
    if n_rpo == 0 { return 0 }

    // Part 1: Intra-block & single-predecessor Load CSE + Store-to-Load Forwarding
    // Uses epoch-stamped open-addressed table in OptCtx (O(1) clear, zero SwissTable calls!)
    opt_vec_fill(mut ctx.af_need_out, n_rpo, 0)
    var r: i64 = 1
    while r < n_rpo {
        if fcfg.pred_len[r] == 1 {
            let pr = fcfg.preds[fcfg.pred_start[r]]
            if pr < r { ctx.af_need_out[pr] = 1 }
        }
        r += 1
    }

    ctx.af_out_keys.clear()
    ctx.af_out_vals.clear()
    opt_vec_ensure(mut ctx.af_out_st, n_rpo)
    opt_vec_fill(mut ctx.af_out_ln, n_rpo, 0)

    var has_alloca_store = false

    r = 0
    while r < n_rpo {
        if ctx.af_slot_keys.len() > 0 {
            ctx.af_ht_epoch += 1
            ctx.af_slot_keys.clear()
            ctx.af_slot_vals.clear()
            ctx.af_slot_pos.clear()
        }
        if r > 0 && fcfg.pred_len[r] == 1 {
            let pr = fcfg.preds[fcfg.pred_start[r]]
            if pr < r && ctx.af_out_ln[pr] > 0 {
                let st = ctx.af_out_st[pr]
                let ln = ctx.af_out_ln[pr]
                var k: i64 = 0
                while k < ln {
                    af_slot_set(mut ctx, ctx.af_out_keys[st + k], ctx.af_out_vals[st + k], 0)
                    k += 1
                }
            }
        }

        var blk_pos: i64 = 0
        var iid = m.bb_first[fcfg.rpo[r]]
        while iid >= 0 {
            let nxt_iid = m.in_next[iid]
            let op = m.in_op[iid]
            blk_pos += 1
            if op == MOP_STORE {
                let va = m.in_a[iid]
                var vb = m.in_b[iid]
                var rlim: i64 = 0
                while vb >= 0 && vb < m.vreg_def.len() && rlim < 8 {
                    let db = m.vreg_def[vb]
                    if db >= 0 && m.in_dead[db] == 0 && m.in_op[db] == MOP_COPY && m.in_a[db] >= 0 {
                        vb = m.in_a[db]
                        rlim += 1
                    } else {
                        break
                    }
                }
                let disp = m.in_imm[iid]
                let mw = m.in_sub[iid]
                let valid_key = va >= 0 && disp >= 0 && disp < 4096 && mw >= 0 && mw < 16
                let key = if valid_key { (va << 16) | (disp << 4) | mw } else { -1 }
                var is_alloca = false
                if va >= 0 && m.vreg_def[va] >= 0 {
                    let da = m.vreg_def[va]
                    if m.in_dead[da] == 0 && m.in_op[da] == MOP_ALLOCA {
                        is_alloca = true
                        has_alloca_store = true
                    }
                }
                if valid_key && vb >= 0 && ctx.af_slot_keys.len() > 0 {
                    let fidx = af_slot_find(ctx, key)
                    if fidx >= 0 && ctx.af_slot_vals[fidx] == vb {
                        mir_remove_inst(mut m, iid)
                        changes += 1
                        iid = nxt_iid
                        continue
                    }
                }
                if is_alloca && mw == MW_I64 {
                    // Alloca i64 field store: keep non-overlapping keys
                } else if ctx.af_slot_keys.len() > 0 {
                    if slp_is_fresh_alloc_fast(m, va, ctx.fn_kind) && disp >= 0 {
                        let sbytes = mir_mw_bytes(mw)
                        var w: i64 = 0
                        var ki: i64 = 0
                        let nsk = ctx.af_slot_keys.len()
                        while ki < nsk {
                            let k0 = ctx.af_slot_keys[ki]
                            let kmw = k0 & 15
                            let kdisp = (k0 >> 4) & 4095
                            let kva = k0 >> 16
                            let kbytes = mir_mw_bytes(kmw)
                            var keep = false
                            if kva == va {
                                if disp + sbytes <= kdisp || kdisp + kbytes <= disp { keep = true }
                            } else if slp_is_fresh_alloc_fast(m, kva, ctx.fn_kind) {
                                keep = true
                            } else if !is_alloca && kmw == MW_I64 && (kdisp == 0 || kdisp == 8 || kdisp == 16) && is_vec_hdr_ptr(m, kva) {
                                keep = true
                            }
                            if keep {
                                if w != ki {
                                    ctx.af_slot_keys[w] = k0
                                    ctx.af_slot_vals[w] = ctx.af_slot_vals[ki]
                                    ctx.af_slot_pos[w] = ctx.af_slot_pos[ki]
                                }
                                w += 1
                            }
                            ki += 1
                        }
                        if w != nsk {
                            while ctx.af_slot_keys.len() > w {
                                let _ = ctx.af_slot_keys.pop()
                                let _ = ctx.af_slot_vals.pop()
                                let _ = ctx.af_slot_pos.pop()
                            }
                            af_ht_rebuild(mut ctx)
                        }
                    } else {
                        ctx.af_ht_epoch += 1
                        ctx.af_slot_keys.clear()
                        ctx.af_slot_vals.clear()
                        ctx.af_slot_pos.clear()
                    }
                }
                if valid_key {
                    let pval = if mw == MW_F64 || mw == MW_F32 { blk_pos } else { -1 }
                    af_slot_set(mut ctx, key, vb, pval)
                }
            } else if op == MOP_LOAD {
                let va = m.in_a[iid]
                let disp = m.in_imm[iid]
                let mw = m.in_sub[iid]
                if va >= 0 && disp >= 0 && disp < 4096 && mw >= 0 && mw < 16 {
                    let key = (va << 16) | (disp << 4) | mw
                    let fidx = if ctx.af_slot_keys.len() > 0 { af_slot_find(ctx, key) } else { -1 }
                    if fidx >= 0 {
                        let fv = ctx.af_slot_vals[fidx]
                        let is_fp_heap = (mw == MW_F64 || mw == MW_F32) && !is_vec_hdr_ptr(m, va)
                        let dist_ok = !is_fp_heap || (blk_pos - ctx.af_slot_pos[fidx] <= 16)
                        if dist_ok && fv >= 0 && types_copy_compat(m.in_ty[iid], m.vreg_ty[fv]) {
                            ic_to_copy(mut m, iid, fv)
                            made_copy = true
                            changes += 1
                        } else if m.in_dst[iid] >= 0 {
                            ctx.af_slot_vals[fidx] = m.in_dst[iid]
                            if mw == MW_F64 || mw == MW_F32 {
                                ctx.af_slot_pos[fidx] = blk_pos
                            }
                        }
                    } else if m.in_dst[iid] >= 0 {
                        let pval = if mw == MW_F64 || mw == MW_F32 { blk_pos } else { 0 }
                        af_slot_set(mut ctx, key, m.in_dst[iid], pval)
                    }
                }
            } else if ctx.af_slot_keys.len() > 0 && (ctx.opt_flags[op] & 2) != 0 {
                if op == MOP_CALL && fn_is_ro_cached(m, m.in_imm[iid], 1, mut ctx) {
                    // Read-only callee cannot modify memory slots
                } else if is_vec_elem_store_idx_fast(m, iid, ctx.fn_kind) ||
                          (op == MOP_VSTORE && slp_is_fresh_alloc_fast(m, m.in_a[iid], ctx.fn_kind))
                {
                    var w: i64 = 0
                    var ki: i64 = 0
                    let nsk = ctx.af_slot_keys.len()
                    while ki < nsk {
                        let key = ctx.af_slot_keys[ki]
                        let kmw = key & 15
                        let kdisp = (key >> 4) & 4095
                        let kva = key >> 16
                        if kmw == MW_I64 && (kdisp == 0 || kdisp == 8 || kdisp == 16) && is_vec_hdr_ptr(m, kva) {
                            if w != ki {
                                ctx.af_slot_keys[w] = key
                                ctx.af_slot_vals[w] = ctx.af_slot_vals[ki]
                                ctx.af_slot_pos[w] = ctx.af_slot_pos[ki]
                            }
                            w += 1
                        }
                        ki += 1
                    }
                    if w != nsk {
                        while ctx.af_slot_keys.len() > w {
                            let _ = ctx.af_slot_keys.pop()
                            let _ = ctx.af_slot_vals.pop()
                            let _ = ctx.af_slot_pos.pop()
                        }
                        af_ht_rebuild(mut ctx)
                    }
                } else {
                    ctx.af_ht_epoch += 1
                    ctx.af_slot_keys.clear()
                    ctx.af_slot_vals.clear()
                    ctx.af_slot_pos.clear()
                }
            }
            iid = nxt_iid
        }

        if ctx.af_need_out[r] != 0 && ctx.af_slot_keys.len() > 0 && ctx.af_slot_keys.len() <= 32 {
            ctx.af_out_st[r] = ctx.af_out_keys.len()
            var k: i64 = 0
            while k < ctx.af_slot_keys.len() {
                ctx.af_out_keys.push(ctx.af_slot_keys[k])
                ctx.af_out_vals.push(ctx.af_slot_vals[k])
                k += 1
            }
            ctx.af_out_ln[r] = ctx.af_slot_keys.len()
        }
        r += 1
    }

    // Part 2 ONLY runs if Part 1 actually saw a store to a `MOP_ALLOCA`!
    if has_alloca_store {
        mir_fcfg_ensure(m, fid, CFG_LOOPS, mut fcfg, mut sc)

        let nvregs = m.vreg_ty.len()
        let st_head_ep = mir_scratch_next_vr(mut sc, nvregs)
        let esc_ep = mir_scratch_next_vr2(mut sc, nvregs)
        ctx.af_st_disp.clear()
        ctx.af_st_mw.clear()
        ctx.af_st_val.clear()
        ctx.af_st_rpo.clear()
        ctx.af_st_next.clear()
        ctx.af_clob_base.clear()
        ctx.af_clob_rpo.clear()

        r = 0
        while r < n_rpo {
            var iid = m.bb_first[fcfg.rpo[r]]
            while iid >= 0 {
                let op = m.in_op[iid]
                if op == MOP_STORE {
                    let va = m.in_a[iid]
                    if va >= 0 && va < nvregs && m.vreg_def[va] >= 0 && m.in_op[m.vreg_def[va]] == MOP_ALLOCA {
                        let sidx = ctx.af_st_disp.len()
                        let prev_h = if sc.vr_epoch[va] == st_head_ep { sc.vr_val[va] } else { -1 }
                        sc.vr_epoch[va] = st_head_ep
                        sc.vr_val[va] = sidx
                        ctx.af_st_disp.push(m.in_imm[iid])
                        ctx.af_st_mw.push(m.in_sub[iid])
                        ctx.af_st_val.push(m.in_b[iid])
                        ctx.af_st_rpo.push(r)
                        ctx.af_st_next.push(prev_h)
                    }
                    let vb = m.in_b[iid]
                    if vb >= 0 && vb < nvregs && m.vreg_def[vb] >= 0 && m.in_op[m.vreg_def[vb]] == MOP_ALLOCA {
                        sc.vr2_epoch[vb] = esc_ep
                    }
                } else if op == MOP_LOAD || op == MOP_BR_ICMP || op == MOP_ICMP {
                    // Safe non-escaping base/compare uses of alloca pointer
                } else if op == MOP_CALL {
                    let ast = m.in_aux_start[iid]
                    let aln = m.in_aux_len[iid]
                    var has_alloca_arg = false
                    var ak: i64 = 0
                    while ak < aln {
                        let av = m.aux_a[ast + ak]
                        if av >= 0 && av < nvregs && m.vreg_def[av] >= 0 && m.in_op[m.vreg_def[av]] == MOP_ALLOCA {
                            has_alloca_arg = true
                            break
                        }
                        ak += 1
                    }
                    if has_alloca_arg {
                        let callee = m.in_imm[iid]
                        let is_ro = fn_is_ro_cached(m, callee, 0, mut ctx)
                        let is_drop = !is_ro && callee >= 0 && callee < ctx.fn_kind.len() &&
                                      (ctx.fn_kind[callee] & FNK_DROP_BUF) != 0
                        ak = 0
                        while ak < aln {
                            let av = m.aux_a[ast + ak]
                            if av >= 0 && av < nvregs && m.vreg_def[av] >= 0 && m.in_op[m.vreg_def[av]] == MOP_ALLOCA {
                                if is_ro {
                                    // Read-only non-ptr-returning call neither mutates nor escapes `av`
                                } else if is_drop {
                                    ctx.af_clob_base.push(av)
                                    ctx.af_clob_rpo.push(r)
                                } else {
                                    sc.vr2_epoch[av] = esc_ep
                                }
                            }
                            ak += 1
                        }
                    }
                } else {
                    let mask = ctx.op_mask[op]
                    if (mask & 1) != 0 {
                        let va = m.in_a[iid]
                        if va >= 0 && va < nvregs && m.vreg_def[va] >= 0 && m.in_op[m.vreg_def[va]] == MOP_ALLOCA {
                            sc.vr2_epoch[va] = esc_ep
                        }
                    }
                    if (mask & 2) != 0 {
                        let vb = m.in_b[iid]
                        if vb >= 0 && vb < nvregs && m.vreg_def[vb] >= 0 && m.in_op[m.vreg_def[vb]] == MOP_ALLOCA {
                            sc.vr2_epoch[vb] = esc_ep
                        }
                    }
                    if (mask & 4) != 0 {
                        let vc = m.in_c[iid]
                        if vc >= 0 && vc < nvregs && m.vreg_def[vc] >= 0 && m.in_op[m.vreg_def[vc]] == MOP_ALLOCA {
                            sc.vr2_epoch[vc] = esc_ep
                        }
                    }
                    if (mask & 8) != 0 {
                        let ast = m.in_aux_start[iid]
                        let aln = m.in_aux_len[iid]
                        var ak: i64 = 0
                        while ak < aln {
                            let av = if op == MOP_PHI { m.aux_b[ast + ak] } else { m.aux_a[ast + ak] }
                            if av >= 0 && av < nvregs && m.vreg_def[av] >= 0 && m.in_op[m.vreg_def[av]] == MOP_ALLOCA {
                                sc.vr2_epoch[av] = esc_ep
                            }
                            ak += 1
                        }
                    }
                }
                iid = m.in_next[iid]
            }
            r += 1
        }

        if ctx.af_st_disp.len() > 0 {
            var reach_cache_base = Vec[i64].with_capacity(8)
            var reach_cache_off = Vec[i64].with_capacity(8)
            var reach_buf = Vec[i64].with_capacity(0)

            r = 0
            while r < n_rpo {
                let bb = fcfg.rpo[r]
                let r_pre = fcfg.dom_pre[r]
                let r_end = fcfg.dom_end[r]
                var iid = m.bb_first[bb]
                while iid >= 0 {
                    if m.in_op[iid] == MOP_LOAD && m.in_sub[iid] == MW_I64 {
                        let va = m.in_a[iid]
                        let disp = m.in_imm[iid]
                        if va >= 0 && va < nvregs && sc.vr_epoch[va] == st_head_ep &&
                           sc.vr2_epoch[va] != esc_ep
                        {
                            var dom_val: i64 = -1
                            var dom_sr: i64 = -1
                            var dom_cnt: i64 = 0
                            var conflict = false
                            var si = sc.vr_val[va]
                            while si >= 0 {
                                let sr = ctx.af_st_rpo[si]
                                let sd = ctx.af_st_disp[si]
                                let smw = ctx.af_st_mw[si]
                                let overlaps = smw != MW_I64 || (sd > disp - 8 && sd < disp + 8)
                                if sr == r {
                                    conflict = true
                                    break
                                }
                                let sr_pre = fcfg.dom_pre[sr]
                                if smw == MW_I64 && sd == disp && sr_pre <= r_pre && r_pre < fcfg.dom_end[sr] &&
                                   fcfg.loop_depth[sr] == 0
                                {
                                    dom_val = ctx.af_st_val[si]
                                    dom_sr = sr
                                    dom_cnt += 1
                                } else if overlaps {
                                    if fcfg.loop_depth[r] == 0 && r_pre <= sr_pre && sr_pre < r_end {
                                        // post-dominated store does not conflict
                                    } else {
                                        conflict = true
                                        break
                                    }
                                }
                                si = ctx.af_st_next[si]
                            }
                            if !conflict && dom_cnt == 1 && dom_val >= 0 && dom_sr >= 0 &&
                               types_copy_compat(m.in_ty[iid], m.vreg_ty[dom_val])
                            {
                                var clob_ok = true
                                if ctx.af_clob_base.len() > 0 {
                                    var ci: i64 = 0
                                    var has_clob = false
                                    while ci < ctx.af_clob_base.len() {
                                        if ctx.af_clob_base[ci] == va {
                                            has_clob = true
                                            if ctx.af_clob_rpo[ci] == dom_sr || ctx.af_clob_rpo[ci] == r {
                                                clob_ok = false
                                                break
                                            }
                                        }
                                        ci += 1
                                    }
                                    if clob_ok && has_clob {
                                        var cache_off: i64 = -1
                                        var ki: i64 = 0
                                        while ki < reach_cache_base.len() {
                                            if reach_cache_base[ki] == va {
                                                cache_off = reach_cache_off[ki]
                                                break
                                            }
                                            ki += 1
                                        }
                                        if cache_off < 0 {
                                            cache_off = reach_buf.len()
                                            var vis = Vec[i64].zeroed(n_rpo)
                                            ci = 0
                                            while ci < ctx.af_clob_base.len() {
                                                if ctx.af_clob_base[ci] == va {
                                                    mark_fcfg_reachable(m, fcfg, sc, ctx.af_clob_rpo[ci], mut vis)
                                                }
                                                ci += 1
                                            }
                                            var vi: i64 = 0
                                            while vi < n_rpo {
                                                reach_buf.push(vis[vi])
                                                vi += 1
                                            }
                                            reach_cache_base.push(va)
                                            reach_cache_off.push(cache_off)
                                        }
                                        if reach_buf[cache_off + r] != 0 {
                                            clob_ok = false
                                        }
                                    }
                                }
                                if clob_ok {
                                    ic_to_copy(mut m, iid, dom_val)
                                    made_copy = true
                                    changes += 1
                                }
                            }
                        }
                    }
                    iid = m.in_next[iid]
                }
                r += 1
            }
        }
    }

    if made_copy {
        let _ = opt_copy_prop_fast(mut m, fid, mut sc)
    }
    changes
}

// ===========================================================================
// 16. Pass 15: Additive Accumulator Tail-Recursion Elimination (`opt_accum_tco`)
// ===========================================================================

/// Rewrites associative-commutative additive self-recursion
/// (`return k + self(args...)` or `jmp ret_bb` with `ret_bb = phi + ret`)
/// into a loop maintaining a running accumulator PHI `acc`.
pub fn opt_accum_tco(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    if m.fn_ret_ty[fid] != MT_I64 { return 0 }
    let entry = m.fn_entry_bb[fid]
    let nparams = m.fn_nparams[fid]
    if nparams <= 0 { return 0 }

    // Fast pre-check before CFG or use-count allocation: require a self-call -> ADD -> RET/JMP pattern
    var has_cand = false
    var scan_bb = m.fn_bb_first[fid]
    while scan_bb >= 0 {
        if m.bb_dead[scan_bb] == 0 {
            let term = m.bb_last[scan_bb]
            if term >= 0 {
                let top = m.in_op[term]
                if top == MOP_RET || top == MOP_JMP {
                    let add_iid = m.in_prev[term]
                    if add_iid >= 0 && m.in_op[add_iid] == MOP_ADD {
                        let call_iid = m.in_prev[add_iid]
                        if call_iid >= 0 && m.in_op[call_iid] == MOP_CALL &&
                           m.in_imm[call_iid] == fid && m.in_aux_len[call_iid] == nparams
                        {
                            has_cand = true
                            break
                        }
                    }
                }
            }
        }
        scan_bb = m.bb_fn_next[scan_bb]
    }
    if !has_cand { return 0 }

    let cfg = mir_analyze_cfg(m, fid, CFG_EDGES)
    if cfg.n_rpo == 0 || cfg.pred_len[0] != 0 { return 0 }

    // Reject if any alloca, tailcall, or void return exists
    var ri: i64 = 0
    while ri < cfg.n_rpo {
        var iid = m.bb_first[cfg.rpo[ri]]
        while iid >= 0 {
            let op = m.in_op[iid]
            if op == MOP_ALLOCA || op == MOP_TAILCALL || op == MOP_TAILCALL_IND { return 0 }
            if op == MOP_RET && m.in_a[iid] < 0 { return 0 }
            iid = m.in_next[iid]
        }
        ri += 1
    }

    // Discover candidate sites first, then count uses ONLY for their candidate vregs (zero module-sized alloc!)
    var raw_bb = Vec[i64].with_capacity(2)
    var raw_call = Vec[i64].with_capacity(2)
    var raw_add = Vec[i64].with_capacity(2)
    var raw_term_v = Vec[i64].with_capacity(2)
    var raw_ret_phi = Vec[i64].with_capacity(2)
    var raw_cand_val = Vec[i64].with_capacity(2)
    var raw_cdst = Vec[i64].with_capacity(2)
    var cand_uses = HashMap.with_capacity(8)

    ri = 0
    while ri < cfg.n_rpo {
        let bb = cfg.rpo[ri]
        let term = m.bb_last[bb]
        if term >= 0 {
            var cand_val: i64 = -1
            var ret_phi: i64 = -1
            if m.in_op[term] == MOP_RET {
                cand_val = m.in_a[term]
            } else if m.in_op[term] == MOP_JMP {
                let rbb = m.in_imm[term]
                let rfirst = m.bb_first[rbb]
                let rlast = m.bb_last[rbb]
                if rfirst >= 0 && rlast >= 0 && m.in_op[rfirst] == MOP_PHI &&
                   m.in_next[rfirst] == rlast && m.in_op[rlast] == MOP_RET &&
                   m.in_a[rlast] == m.in_dst[rfirst]
                {
                    cand_val = phi_find_val(m, rfirst, bb)
                    ret_phi = rfirst
                }
            }
            if cand_val >= 0 {
                let add_iid = m.in_prev[term]
                if add_iid >= 0 && m.in_op[add_iid] == MOP_ADD && m.in_dst[add_iid] == cand_val {
                    let call_iid = m.in_prev[add_iid]
                    if call_iid >= 0 && m.in_op[call_iid] == MOP_CALL &&
                       m.in_imm[call_iid] == fid && m.in_aux_len[call_iid] == nparams
                    {
                        let cdst = m.in_dst[call_iid]
                        if cdst >= 0 {
                            var other: i64 = -1
                            if m.in_a[add_iid] == cdst && m.in_b[add_iid] != cdst {
                                other = m.in_b[add_iid]
                            } else if m.in_b[add_iid] == cdst && m.in_a[add_iid] != cdst {
                                other = m.in_a[add_iid]
                            }
                            if other >= 0 {
                                raw_bb.push(bb)
                                raw_call.push(call_iid)
                                raw_add.push(add_iid)
                                raw_term_v.push(other)
                                raw_ret_phi.push(ret_phi)
                                raw_cand_val.push(cand_val)
                                raw_cdst.push(cdst)
                                cand_uses.insert(cand_val, 0)
                                cand_uses.insert(cdst, 0)
                            }
                        }
                    }
                }
            }
        }
        ri += 1
    }

    if raw_bb.len() == 0 { return 0 }

    ri = 0
    while ri < cfg.n_rpo {
        var iid = m.bb_first[cfg.rpo[ri]]
        while iid >= 0 {
            let op = m.in_op[iid]
            let mask = mir_op_vreg_mask(op)
            if (mask & 1) != 0 && m.in_a[iid] >= 0 && cand_uses.contains(m.in_a[iid]) {
                cand_uses.insert(m.in_a[iid], cand_uses.get_or(m.in_a[iid], 0) + 1)
            }
            if (mask & 2) != 0 && m.in_b[iid] >= 0 && cand_uses.contains(m.in_b[iid]) {
                cand_uses.insert(m.in_b[iid], cand_uses.get_or(m.in_b[iid], 0) + 1)
            }
            if (mask & 4) != 0 && m.in_c[iid] >= 0 && cand_uses.contains(m.in_c[iid]) {
                cand_uses.insert(m.in_c[iid], cand_uses.get_or(m.in_c[iid], 0) + 1)
            }
            if (mask & 8) != 0 {
                let st = m.in_aux_start[iid]
                let ln = m.in_aux_len[iid]
                var k: i64 = 0
                while k < ln {
                    let av = if op == MOP_PHI { m.aux_b[st + k] } else { m.aux_a[st + k] }
                    if av >= 0 && cand_uses.contains(av) {
                        cand_uses.insert(av, cand_uses.get_or(av, 0) + 1)
                    }
                    k += 1
                }
            }
            iid = m.in_next[iid]
        }
        ri += 1
    }

    var site_bb = Vec[i64].with_capacity(raw_bb.len())
    var site_call = Vec[i64].with_capacity(raw_bb.len())
    var site_add = Vec[i64].with_capacity(raw_bb.len())
    var site_term_v = Vec[i64].with_capacity(raw_bb.len())
    var site_ret_phi = Vec[i64].with_capacity(raw_bb.len())
    var rwi: i64 = 0
    while rwi < raw_bb.len() {
        if cand_uses.get_or(raw_cand_val[rwi], 0) == 1 && cand_uses.get_or(raw_cdst[rwi], 0) == 1 {
            site_bb.push(raw_bb[rwi])
            site_call.push(raw_call[rwi])
            site_add.push(raw_add[rwi])
            site_term_v.push(raw_term_v[rwi])
            site_ret_phi.push(raw_ret_phi[rwi])
        }
        rwi += 1
    }

    let n_sites = site_bb.len()
    if n_sites == 0 { return 0 }

    // Collect MOP_ARG vregs in entry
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

    // Split entry -> entry (MOP_ARG + const 0 + JMP hdr_bb) and hdr_bb
    let hdr_bb = mir_add_bb(mut m, fid)
    var cur = m.bb_first[entry]
    while cur >= 0 {
        let nxt = m.in_next[cur]
        if m.in_op[cur] != MOP_ARG {
            mir_move_inst_end(mut m, cur, hdr_bb)
        }
        cur = nxt
    }
    let scnt = mir_bb_succ_count(m, hdr_bb)
    var sk: i64 = 0
    while sk < scnt {
        let sbb = mir_bb_succ_at(m, hdr_bb, sk)
        phi_replace_pred(mut m, sbb, entry, hdr_bb)
        sk += 1
    }
    var si: i64 = 0
    while si < n_sites {
        if site_bb[si] == entry { site_bb[si] = hdr_bb }
        si += 1
    }
    let acc_zero = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, entry, MOP_CONST_I64, MT_I64, 0, acc_zero, -1, -1, -1, 0)
    let _ = mir_emit(mut m, entry, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, hdr_bb)

    // Create parameter PHIs + accumulator PHI
    var param_phis = Vec[i64].zeroed(nparams)
    pi = 0
    while pi < nparams {
        param_phis[pi] = -1
        if param_vregs[pi] >= 0 {
            let pv = mir_new_vreg(mut m, param_tys[pi])
            param_phis[pi] = pv
            mir_replace_all_uses(mut m, fid, param_vregs[pi], pv)
            // Keep `site_term_v` in sync if it referenced a parameter directly!
            si = 0
            while si < n_sites {
                if site_term_v[si] == param_vregs[pi] { site_term_v[si] = pv }
                si += 1
            }
        }
        pi += 1
    }

    let tco_acc = mir_new_vreg(mut m, MT_I64)
    var acc_nexts = Vec[i64].with_capacity(n_sites)
    si = 0
    while si < n_sites {
        let sbb = site_bb[si]
        let term = m.bb_last[sbb]
        let an = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit_before(mut m, term, MOP_ADD, MT_I64, 0, an, tco_acc, site_term_v[si], -1, 0)
        acc_nexts.push(an)
        si += 1
    }

    // Emit parameter PHIs in hdr_bb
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

    // Emit accumulator PHI in hdr_bb
    var abbs = Vec[i64].with_capacity(n_sites + 1)
    var avals = Vec[i64].with_capacity(n_sites + 1)
    abbs.push(entry)
    avals.push(acc_zero)
    si = 0
    while si < n_sites {
        abbs.push(site_bb[si])
        avals.push(acc_nexts[si])
        si += 1
    }
    let _ = mir_emit_phi(mut m, hdr_bb, MT_I64, tco_acc, abbs, avals)

    // Rewrite each accumulator-tail site to JMP hdr_bb
    si = 0
    while si < n_sites {
        let sbb = site_bb[si]
        let term = m.bb_last[sbb]
        if site_ret_phi[si] >= 0 {
            let _ = phi_remove_pred_inst(mut m, site_ret_phi[si], sbb)
        }
        mir_remove_inst(mut m, site_add[si])
        mir_remove_inst(mut m, site_call[si])
        mir_set_term_jmp(mut m, term, hdr_bb)
        si += 1
    }

    // Update every surviving MOP_RET in `fid` to add `tco_acc`!
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            let term = m.bb_last[bb]
            if term >= 0 && m.in_op[term] == MOP_RET && m.in_a[term] >= 0 {
                let rv = m.in_a[term]
                let fsum = mir_new_vreg(mut m, MT_I64)
                let _ = mir_emit_before(mut m, term, MOP_ADD, MT_I64, 0, fsum, tco_acc, rv, -1, 0)
                m.in_a[term] = fsum
            }
        }
        bb = m.bb_fn_next[bb]
    }

    n_sites
}

// ===========================================================================
// 17. Pass 16: Counted Pure Loop Unrolling (`opt_loop_unroll`)
// ===========================================================================

fn unroll_remap(vmap: HashMap, v: i64) -> i64 {
    if v < 0 { return -1 }
    vmap.get_or(v, v)
}

/// Unrolls small single-body pure counted loops (16x for <= 5 insts, 8x for <= 8 insts)
/// into a fast unrolled main loop followed by the original scalar cleanup loop.
/// Enables subsequent `opt_instcombine` to collapse composed modular-affine recurrences!
fn full_unroll_remap_bb(bb_map: HashMap, b: i64) -> i64 {
    bb_map.get_or(b, b)
}

/// Fully unrolls small single-exit constant-trip counted loops (`trip` in `1..=8`,
/// step `+1`, no calls/allocas/traps, `body_insts * trip <= 260`), including loops
/// containing inner loops (so triangular nests like `for i in 0..5 { for j in i+1..5 }`
/// unfold cleanly after SCCP).
fn autovec_f64_emit_pack(mut m: MirMod, bb: i64, vty: i64, vsub: i64, lanes: Vec[i64]) -> i64 {
    let n = lanes.len()
    var all_same = true
    var k: i64 = 1
    while k < n {
        if lanes[k] != lanes[0] { all_same = false; break }
        k += 1
    }
    var cur = mir_new_vreg(mut m, vty)
    let _ = mir_emit(mut m, bb, MOP_VSPLAT, vty, vsub, cur, lanes[0], -1, -1, 0)
    if all_same { return cur }
    k = 1
    while k < n {
        let nxt = mir_new_vreg(mut m, vty)
        let _ = mir_emit(mut m, bb, MOP_VINSERT, vty, vsub, nxt, cur, lanes[k], -1, k)
        cur = nxt
        k += 1
    }
    cur
}

fn autovec_f64_is_scalar_i64_op(op: i64) -> bool {
    op == MOP_ADD || op == MOP_SUB || op == MOP_MUL || op == MOP_ASHR ||
    op == MOP_LSHR || op == MOP_SHL || op == MOP_AND || op == MOP_OR ||
    op == MOP_XOR || op == MOP_LEA || op == MOP_CONST_I64 || op == MOP_COPY
}

fn autovec_f64_is_elem_fop(op: i64) -> bool {
    op == MOP_FADD || op == MOP_FSUB || op == MOP_FMUL || op == MOP_FDIV ||
    op == MOP_FSQRT || op == MOP_FMIN || op == MOP_FMAX || op == MOP_FABS
}

fn autovec_f64_map_vop(op: i64) -> i64 {
    if op == MOP_FADD { return MOP_VADD }
    if op == MOP_FSUB { return MOP_VSUB }
    if op == MOP_FMUL { return MOP_VMUL }
    if op == MOP_FDIV { return MOP_VDIV }
    if op == MOP_FSQRT { return MOP_VSQRT }
    if op == MOP_FMIN { return MOP_VMIN }
    if op == MOP_FMAX { return MOP_VMAX }
    MOP_VABS
}

fn autovec_f64_get_vec(
    mut m: MirMod,
    prep_bb: i64,
    vty: i64,
    vsub: i64,
    v: i64,
    mut vmap: HashMap,
    mut splat_cache: HashMap,
) -> i64 {
    if vmap.contains(v) { return vmap.get_or(v, -1) }
    if splat_cache.contains(v) { return splat_cache.get_or(v, -1) }
    let sv = mir_new_vreg(mut m, vty)
    let _ = mir_emit(mut m, prep_bb, MOP_VSPLAT, vty, vsub, sv, v, -1, -1, 0)
    splat_cache.insert(v, sv)
    sv
}

/// General counted `f64` loop auto-vectorizer (`opt_autovec_f64_loop`):
/// Vectorizes counted `for iv in start..limit` (`step == +1`, `CC_SLT`) loops
/// containing contiguous `f64` loads/stores, elementwise `f64` ALU (`+,-,*,/,sqrt,min,max,abs`),
/// per-lane `i64 -> f64` expressions, and `0..4` exact left-to-right ordered `f64`
/// reductions (`acc (+|-) term`), into 4-wide (`f64x4`) or 2-wide (`f64x2`) SIMD
/// with bit-identical IEEE-754 rounding.
pub fn opt_autovec_f64_loop(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
    let n_rpo = cfg.n_rpo
    if n_rpo <= 2 { return 0 }

    let store_sub_f64_8 = mir_pack_store_idx_sub(MW_F64, 8)
    let empty_map = HashMap.new()
    var vectorized: i64 = 0
    var done_hdrs = HashMap.with_capacity(8)

    var r: i64 = 1
    while r < n_rpo {
        let hdr = cfg.rpo[r]
        if cfg.is_loop_hdr[r] != 0 && cfg.pred_len[r] == 2 && !done_hdrs.contains(hdr) {
            let ps = cfg.pred_start[r]
            var pre_r: i64 = -1
            var latch_r: i64 = -1
            var pk: i64 = 0
            while pk < 2 {
                let u = cfg.preds[ps + pk]
                if mir_dominates(cfg, r, u) { latch_r = u } else { pre_r = u }
                pk += 1
            }
            let hterm = m.bb_last[hdr]
            if pre_r >= 0 && latch_r >= 0 && hterm >= 0 &&
               m.in_op[hterm] == MOP_BR_ICMP && m.in_sub[hterm] == CC_SLT
            {
                let pre_bb = cfg.rpo[pre_r]
                let latch_bb = cfg.rpo[latch_r]
                // Header must have 1 MT_I64 IV PHI + 0..4 MT_F64 reduction PHIs
                var iv_phi: i64 = -1
                var red_phis = Vec[i64].with_capacity(4)
                var hdr_ok = true
                var hi = m.bb_first[hdr]
                while hi >= 0 && hi != hterm {
                    let hop = m.in_op[hi]
                    if hop == MOP_PHI {
                        if m.in_aux_len[hi] != 2 { hdr_ok = false; break }
                        let pty = m.in_ty[hi]
                        if pty == MT_I64 {
                            if iv_phi >= 0 { hdr_ok = false; break }
                            iv_phi = hi
                        } else if pty == MT_F64 {
                            red_phis.push(hi)
                            if red_phis.len() > 4 { hdr_ok = false; break }
                        } else {
                            hdr_ok = false; break
                        }
                    } else if hop != MOP_NOP && hop != MOP_CONST_I64 && hop != MOP_CONST_F64 {
                        hdr_ok = false; break
                    }
                    hi = m.in_next[hi]
                }

                let iv_v = if iv_phi >= 0 { m.in_dst[iv_phi] } else { -1 }
                let limit_v = m.in_b[hterm]
                if hdr_ok && iv_phi >= 0 && m.in_a[hterm] == iv_v &&
                   licm_vreg_is_inv(m, cfg, r, empty_map, limit_v)
                {
                    let body0 = mir_unpack_true_bb(m.in_imm[hterm])
                    let exit_bb = mir_unpack_false_bb(m.in_imm[hterm])
                    if body0 != hdr && exit_bb != hdr && body0 != exit_bb {
                        // Walk linear chain of single-pred body blocks to latch_bb
                        var body_bbs = Vec[i64].with_capacity(8)
                        var body_set = HashMap.with_capacity(8)
                        var bchk_idx = Vec[i64].with_capacity(4)
                        var bchk_len = Vec[i64].with_capacity(4)
                        var chain_ok = true
                        var cur = body0
                        var steps: i64 = 0
                        while steps < 12 {
                            steps += 1
                            let cr = cfg.bb_to_rpo.get_or(cur, -1)
                            if cr <= 0 || cfg.pred_len[cr] != 1 || body_set.contains(cur) {
                                chain_ok = false; break
                            }
                            if m.bb_first[cur] >= 0 && m.in_op[m.bb_first[cur]] == MOP_PHI {
                                chain_ok = false; break
                            }
                            body_bbs.push(cur)
                            body_set.insert(cur, 1)
                            let ct = m.bb_last[cur]
                            if ct < 0 { chain_ok = false; break }
                            let ctop = m.in_op[ct]
                            if ctop == MOP_JMP {
                                if m.in_imm[ct] != hdr || cur != latch_bb { chain_ok = false }
                                break
                            } else if ctop == MOP_BR_ICMP && m.in_sub[ct] == CC_ULT {
                                let tb = mir_unpack_true_bb(m.in_imm[ct])
                                let fb = mir_unpack_false_bb(m.in_imm[ct])
                                if mir_bb_is_trap(m, fb) {
                                    bchk_idx.push(m.in_a[ct])
                                    bchk_len.push(m.in_b[ct])
                                    cur = tb
                                } else {
                                    chain_ok = false; break
                                }
                            } else {
                                chain_ok = false; break
                            }
                        }
                        if steps >= 12 { chain_ok = false }

                        if chain_ok && body_bbs.len() > 0 && body_bbs[body_bbs.len() - 1] == latch_bb {
                            let nred = red_phis.len()
                            let iv_init = phi_find_val(m, iv_phi, pre_bb)
                            let iv_next_v = phi_find_val(m, iv_phi, latch_bb)

                            var red_v = Vec[i64].with_capacity(nred)
                            var red_next = Vec[i64].with_capacity(nred)
                            var red_init = Vec[i64].with_capacity(nred)
                            var red_upd_iid = Vec[i64].with_capacity(nred)
                            var red_op = Vec[i64].with_capacity(nred)
                            var red_term = Vec[i64].with_capacity(nred)
                            var red_v_to_idx = HashMap.with_capacity(8)
                            var rk: i64 = 0
                            while rk < nred {
                                let rv = m.in_dst[red_phis[rk]]
                                red_v.push(rv)
                                red_init.push(phi_find_val(m, red_phis[rk], pre_bb))
                                red_next.push(phi_find_val(m, red_phis[rk], latch_bb))
                                red_upd_iid.push(-1)
                                red_op.push(-1)
                                red_term.push(-1)
                                red_v_to_idx.insert(rv, rk)
                                rk += 1
                            }

                            // Scan & classify every instruction in body_bbs
                            var all_insts = Vec[i64].with_capacity(48)
                            // cls: 1=inv_hdr, 2=iv_inc, 3=scalar_i64, 4=i64_to_f64, 5=vload, 6=vfop, 7=red_upd, 8=vstore
                            var all_cls = Vec[i64].with_capacity(48)
                            var inv_hdr_map = HashMap.with_capacity(8)
                            var inv_hdr_iids = Vec[i64].with_capacity(4)
                            var inv_hdr_base_ok = HashMap.with_capacity(8)
                            var scalar_i64_set = HashMap.with_capacity(16)
                            var vec_f64_set = HashMap.with_capacity(32)
                            var body_defs = HashMap.with_capacity(48)
                            var red_use_cnt = Vec[i64].zeroed(nred)
                            var iv_inc_iid: i64 = -1
                            var heavy_cnt: i64 = 0
                            var store_cnt: i64 = 0
                            var ld_bases = Vec[i64].with_capacity(8)
                            var ld_offs = Vec[i64].with_capacity(8)
                            var st_bases = Vec[i64].with_capacity(8)
                            var st_offs = Vec[i64].with_capacity(8)
                            var body_ok = true

                            var bi: i64 = 0
                            while bi < body_bbs.len() && body_ok {
                                let b = body_bbs[bi]
                                let bterm = m.bb_last[b]
                                var iid = m.bb_first[b]
                                while iid >= 0 && iid != bterm {
                                    let op = m.in_op[iid]
                                    let dst = m.in_dst[iid]
                                    let ty = m.in_ty[iid]
                                    if dst >= 0 { body_defs.insert(dst, 1) }

                                    if op == MOP_NOP {
                                        iid = m.in_next[iid]; continue
                                    }
                                    // Check if this is `iv_next = iv + 1`
                                    if dst == iv_next_v && op == MOP_ADD && ty == MT_I64 {
                                        let inc1 =
                                            (m.in_a[iid] == iv_v && mir_is_const_i64(m, m.in_b[iid]) && mir_const_i64_val(m, m.in_b[iid]) == 1) ||
                                            (m.in_b[iid] == iv_v && mir_is_const_i64(m, m.in_a[iid]) && mir_const_i64_val(m, m.in_a[iid]) == 1)
                                        if !inc1 || iv_inc_iid >= 0 { body_ok = false; break }
                                        iv_inc_iid = iid
                                        all_insts.push(iid); all_cls.push(2)
                                        iid = m.in_next[iid]; continue
                                    }
                                    // Loop-invariant Vec header load `[hdr + 0/8]`
                                    if op == MOP_LOAD && m.in_sub[iid] == MW_I64 &&
                                       (m.in_imm[iid] == 0 || m.in_imm[iid] == 8) &&
                                       is_vec_hdr_ptr(m, m.in_a[iid]) &&
                                       licm_vreg_is_inv(m, cfg, r, empty_map, m.in_a[iid]) &&
                                       dst >= 0 && (bi == 0 || inv_hdr_base_ok.contains(m.in_a[iid]))
                                    {
                                        inv_hdr_map.insert(dst, iid)
                                        inv_hdr_iids.push(iid)
                                        inv_hdr_base_ok.insert(m.in_a[iid], 1)
                                        all_insts.push(iid); all_cls.push(1)
                                        iid = m.in_next[iid]; continue
                                    }
                                    // Contiguous f64 load `load_idx.f64 [base + idx*8]`
                                    if op == MOP_LOAD_IDX && m.in_sub[iid] == MW_F64 &&
                                       m.in_c[iid] == 8 && m.in_imm[iid] == 0 && dst >= 0
                                    {
                                        let lb = m.in_a[iid]
                                        let lidx = m.in_b[iid]
                                        let base_inv = licm_vreg_is_inv(m, cfg, r, empty_map, lb) || inv_hdr_map.contains(lb)
                                        var loff: i64 = -1
                                        var idx_ok = false
                                        if lidx == iv_v {
                                            idx_ok = true
                                        } else if lidx >= 0 && m.vreg_def[lidx] >= 0 &&
                                                  body_set.contains(m.in_bb[m.vreg_def[lidx]]) &&
                                                  m.in_op[m.vreg_def[lidx]] == MOP_ADD
                                        {
                                            let di = m.vreg_def[lidx]
                                            if m.in_a[di] == iv_v && licm_vreg_is_inv(m, cfg, r, empty_map, m.in_b[di]) {
                                                loff = m.in_b[di]; idx_ok = true
                                            } else if m.in_b[di] == iv_v && licm_vreg_is_inv(m, cfg, r, empty_map, m.in_a[di]) {
                                                loff = m.in_a[di]; idx_ok = true
                                            }
                                        }
                                        if !base_inv || !idx_ok { body_ok = false; break }
                                        vec_f64_set.insert(dst, 1)
                                        ld_bases.push(lb); ld_offs.push(loff)
                                        all_insts.push(iid); all_cls.push(5)
                                        iid = m.in_next[iid]; continue
                                    }
                                    // Contiguous f64 store `store_idx.f64 [base + idx*8], val`
                                    if op == MOP_STORE_IDX && m.in_sub[iid] == store_sub_f64_8 && m.in_imm[iid] == 0 {
                                        let sb = m.in_a[iid]
                                        let sidx = m.in_b[iid]
                                        let sval = m.in_c[iid]
                                        let base_inv = licm_vreg_is_inv(m, cfg, r, empty_map, sb) || inv_hdr_map.contains(sb)
                                        let val_ok = vec_f64_set.contains(sval) || licm_vreg_is_inv(m, cfg, r, empty_map, sval)
                                        var soff: i64 = -1
                                        var idx_ok = false
                                        if sidx == iv_v {
                                            idx_ok = true
                                        } else if sidx >= 0 && m.vreg_def[sidx] >= 0 &&
                                                  body_set.contains(m.in_bb[m.vreg_def[sidx]]) &&
                                                  m.in_op[m.vreg_def[sidx]] == MOP_ADD
                                        {
                                            let di = m.vreg_def[sidx]
                                            if m.in_a[di] == iv_v && licm_vreg_is_inv(m, cfg, r, empty_map, m.in_b[di]) {
                                                soff = m.in_b[di]; idx_ok = true
                                            } else if m.in_b[di] == iv_v && licm_vreg_is_inv(m, cfg, r, empty_map, m.in_a[di]) {
                                                soff = m.in_a[di]; idx_ok = true
                                            }
                                        }
                                        if !base_inv || !idx_ok || !val_ok { body_ok = false; break }
                                        st_bases.push(sb); st_offs.push(soff)
                                        store_cnt += 1
                                        all_insts.push(iid); all_cls.push(8)
                                        iid = m.in_next[iid]; continue
                                    }
                                    // Pure i64 scalar expression depending on iv / invariants / earlier scalar_i64
                                    if (ty == MT_I64 || ty == MT_PTR) && autovec_f64_is_scalar_i64_op(op) && dst >= 0 {
                                        let smask = mir_op_vreg_mask(op)
                                        var s_ok = true
                                        if (smask & 1) != 0 && m.in_a[iid] >= 0 {
                                            let va = m.in_a[iid]
                                            if va != iv_v && !scalar_i64_set.contains(va) && !licm_vreg_is_inv(m, cfg, r, empty_map, va) { s_ok = false }
                                        }
                                        if (smask & 2) != 0 && m.in_b[iid] >= 0 {
                                            let vb = m.in_b[iid]
                                            if vb != iv_v && !scalar_i64_set.contains(vb) && !licm_vreg_is_inv(m, cfg, r, empty_map, vb) { s_ok = false }
                                        }
                                        if (smask & 4) != 0 && m.in_c[iid] >= 0 {
                                            let vc = m.in_c[iid]
                                            if vc != iv_v && !scalar_i64_set.contains(vc) && !licm_vreg_is_inv(m, cfg, r, empty_map, vc) { s_ok = false }
                                        }
                                        if !s_ok { body_ok = false; break }
                                        scalar_i64_set.insert(dst, 1)
                                        all_insts.push(iid); all_cls.push(3)
                                        iid = m.in_next[iid]; continue
                                    }
                                    // i64 -> f64 conversion
                                    if op == MOP_I64_TO_F64 && ty == MT_F64 && dst >= 0 {
                                        let va = m.in_a[iid]
                                        if va != iv_v && !scalar_i64_set.contains(va) && !licm_vreg_is_inv(m, cfg, r, empty_map, va) {
                                            body_ok = false; break
                                        }
                                        vec_f64_set.insert(dst, 1)
                                        all_insts.push(iid); all_cls.push(4)
                                        iid = m.in_next[iid]; continue
                                    }
                                    // f64 reduction update or elementwise f64 op
                                    if ty == MT_F64 && dst >= 0 && autovec_f64_is_elem_fop(op) {
                                        let va = m.in_a[iid]
                                        let vb = m.in_b[iid]
                                        let a_red = red_v_to_idx.get_or(va, -1)
                                        let b_red = if vb >= 0 { red_v_to_idx.get_or(vb, -1) } else { -1 }
                                        if a_red >= 0 || b_red >= 0 {
                                            // Must be the unique reduction update for this red PHI
                                            if a_red >= 0 && b_red >= 0 { body_ok = false; break }
                                            let ri = if a_red >= 0 { a_red } else { b_red }
                                            red_use_cnt[ri] = red_use_cnt[ri] + 1
                                            let term_v = if a_red >= 0 { vb } else { va }
                                            let op_ok = (op == MOP_FADD) || (op == MOP_FSUB && a_red >= 0)
                                            if !op_ok || dst != red_next[ri] || red_upd_iid[ri] >= 0 ||
                                               (!vec_f64_set.contains(term_v) && !licm_vreg_is_inv(m, cfg, r, empty_map, term_v))
                                            {
                                                body_ok = false; break
                                            }
                                            red_upd_iid[ri] = iid
                                            red_op[ri] = op
                                            red_term[ri] = term_v
                                            all_insts.push(iid); all_cls.push(7)
                                            iid = m.in_next[iid]; continue
                                        }
                                        // Regular elementwise f64 op
                                        let a_ok = vec_f64_set.contains(va) || licm_vreg_is_inv(m, cfg, r, empty_map, va)
                                        let is_un = op == MOP_FSQRT || op == MOP_FABS
                                        let b_ok = is_un || vec_f64_set.contains(vb) || licm_vreg_is_inv(m, cfg, r, empty_map, vb)
                                        if !a_ok || !b_ok { body_ok = false; break }
                                        if op == MOP_FDIV || op == MOP_FSQRT { heavy_cnt += 1 }
                                        vec_f64_set.insert(dst, 1)
                                        all_insts.push(iid); all_cls.push(6)
                                        iid = m.in_next[iid]; continue
                                    }
                                    body_ok = false
                                    break
                                }
                                bi += 1
                            }

                            // Verify every reduction PHI matched cleanly (used exactly once in body)
                            rk = 0
                            while rk < nred && body_ok {
                                if red_upd_iid[rk] < 0 || red_use_cnt[rk] != 1 { body_ok = false }
                                rk += 1
                            }

                            // Profitability: require >= 1 heavy op (fdiv/fsqrt) OR >= 2 f64 stores
                            if body_ok && iv_inc_iid >= 0 && (heavy_cnt > 0 || store_cnt >= 2) &&
                               all_insts.len() <= 64
                            {
                                // Verify bounds checks match `iv` (or `iv + inv_off`) with invariant/inv_hdr len
                                var bchk_off = Vec[i64].with_capacity(bchk_idx.len())
                                var guards_ok = true
                                var ci: i64 = 0
                                while ci < bchk_idx.len() && guards_ok {
                                    let bix = bchk_idx[ci]
                                    let bln = bchk_len[ci]
                                    if !(licm_vreg_is_inv(m, cfg, r, empty_map, bln) || inv_hdr_map.contains(bln)) {
                                        guards_ok = false
                                    } else if bix == iv_v {
                                        bchk_off.push(-1)
                                    } else if bix >= 0 && m.vreg_def[bix] >= 0 &&
                                              body_set.contains(m.in_bb[m.vreg_def[bix]]) &&
                                              m.in_op[m.vreg_def[bix]] == MOP_ADD
                                    {
                                        let di = m.vreg_def[bix]
                                        if m.in_a[di] == iv_v && licm_vreg_is_inv(m, cfg, r, empty_map, m.in_b[di]) {
                                            bchk_off.push(m.in_b[di])
                                        } else if m.in_b[di] == iv_v && licm_vreg_is_inv(m, cfg, r, empty_map, m.in_a[di]) {
                                            bchk_off.push(m.in_a[di])
                                        } else {
                                            guards_ok = false
                                        }
                                    } else {
                                        guards_ok = false
                                    }
                                    ci += 1
                                }

                                // Verify non-aliasing between stores and all loads / other stores
                                var alias_b1 = Vec[i64].with_capacity(4)
                                var alias_o1 = Vec[i64].with_capacity(4)
                                var alias_b2 = Vec[i64].with_capacity(4)
                                var alias_o2 = Vec[i64].with_capacity(4)
                                var si: i64 = 0
                                while si < st_bases.len() && guards_ok {
                                    let sb = st_bases[si]
                                    let so = st_offs[si]
                                    let sb_fresh = slp_is_fresh_alloc(m, sb)
                                    var li: i64 = 0
                                    while li < ld_bases.len() && guards_ok {
                                        let lb = ld_bases[li]
                                        let lo = ld_offs[li]
                                        if sb == lb && so == lo {
                                            // Exact same lane address -> safe
                                        } else if sb != lb && sb_fresh && slp_is_fresh_alloc(m, lb) {
                                            // Provably disjoint fresh allocations -> safe!
                                        } else {
                                            if alias_b1.len() >= 4 { guards_ok = false; break }
                                            alias_b1.push(sb); alias_o1.push(so)
                                            alias_b2.push(lb); alias_o2.push(lo)
                                        }
                                        li += 1
                                    }
                                    var sj = si + 1
                                    while sj < st_bases.len() && guards_ok {
                                        let sb2 = st_bases[sj]
                                        let so2 = st_offs[sj]
                                        if sb == sb2 && so == so2 {
                                            // Same lane address -> safe
                                        } else if sb != sb2 && sb_fresh && slp_is_fresh_alloc(m, sb2) {
                                            // Provably disjoint fresh allocations -> safe!
                                        } else {
                                            if alias_b1.len() >= 4 { guards_ok = false; break }
                                            alias_b1.push(sb); alias_o1.push(so)
                                            alias_b2.push(sb2); alias_o2.push(so2)
                                        }
                                        sj += 1
                                    }
                                    si += 1
                                }

                                // Verify no body-defined vreg is used outside body_bbs (except hdr PHIs)
                                if guards_ok {
                                    var ur: i64 = 0
                                    while ur < n_rpo && guards_ok {
                                        let ubb = cfg.rpo[ur]
                                        if !body_set.contains(ubb) {
                                            var ui = m.bb_first[ubb]
                                            while ui >= 0 {
                                                if ubb == hdr && m.in_op[ui] == MOP_PHI {
                                                    ui = m.in_next[ui]; continue
                                                }
                                                let uop = m.in_op[ui]
                                                let umask = mir_op_vreg_mask(uop)
                                                if (umask & 1) != 0 && body_defs.contains(m.in_a[ui]) { guards_ok = false; break }
                                                if (umask & 2) != 0 && body_defs.contains(m.in_b[ui]) { guards_ok = false; break }
                                                if (umask & 4) != 0 && body_defs.contains(m.in_c[ui]) { guards_ok = false; break }
                                                if (umask & 8) != 0 {
                                                    let ast = m.in_aux_start[ui]
                                                    let aln = m.in_aux_len[ui]
                                                    var ak: i64 = 0
                                                    while ak < aln {
                                                        let av = if uop == MOP_PHI { m.aux_b[ast + ak] } else { m.aux_a[ast + ak] }
                                                        if body_defs.contains(av) { guards_ok = false; break }
                                                        ak += 1
                                                    }
                                                }
                                                ui = m.in_next[ui]
                                            }
                                        }
                                        ur += 1
                                    }
                                }

                                if guards_ok {
                                    let is_const_bounds = mir_is_const_i64(m, iv_init) && mir_is_const_i64(m, limit_v)
                                    let const_trip = if is_const_bounds {
                                        mir_const_i64_val(m, limit_v) - mir_const_i64_val(m, iv_init)
                                    } else { 0 }
                                    var has_heavy_fp = false
                                    var hfi: i64 = 0
                                    while hfi < all_insts.len() {
                                        let hop = m.in_op[all_insts[hfi]]
                                        if hop == MOP_FSQRT || hop == MOP_FDIV {
                                            has_heavy_fp = true
                                            break
                                        }
                                        hfi += 1
                                    }
                                    // Skip tiny constant-trip loops (e.g. trip 5) with no heavy FP (sqrt/div)
                                    // and non-power-of-2 tail, where mixed-width stores hurt STLF more than
                                    // 1 vector FMA saves; let small-loop full unrolling emit clean scalars.
                                    let skip_tiny_light = is_const_bounds && const_trip < 8 && !has_heavy_fp &&
                                                          const_trip != 4
                                    let straight_const = !skip_tiny_light && is_const_bounds &&
                                                         const_trip >= 2 && const_trip <= 7 &&
                                                         bchk_idx.len() == 0 && alias_b1.len() == 0 &&
                                                         inv_hdr_iids.len() == 0

                                    if skip_tiny_light {
                                        // Leave for scalar unrolling
                                    } else if straight_const {
                                        // Straight-line constant-trip single vector chunk (`f64x4` for 4..7, `f64x2` for 2..3)!
                                        let w = if const_trip >= 4 { 4 } else { 2 }
                                        let vty = if w == 4 { MT_V256 } else { MT_V128 }
                                        let vsub = if w == 4 { VSUB_F64X4 } else { VSUB_F64X2 }
                                        let init_c = mir_const_i64_val(m, iv_init)

                                        let v_bb = mir_add_bb(mut m, fid)
                                        m.bb_loop_depth[v_bb] = m.bb_loop_depth[pre_bb]
                                        let _ = mir_redirect_term(mut m, pre_bb, hdr, v_bb)
                                        done_hdrs.insert(hdr, 1)

                                        // Per-lane scalar_i64 map keyed by `(vreg << 2) | lane`, plus vector f64 map
                                        var lane_map = HashMap.with_capacity(32)
                                        var lk: i64 = 0
                                        while lk < w {
                                            let cv = mir_new_vreg(mut m, MT_I64)
                                            let _ = mir_emit(mut m, v_bb, MOP_CONST_I64, MT_I64, 0, cv, -1, -1, -1, init_c + lk)
                                            lane_map.insert((iv_v << 2) | lk, cv)
                                            lk += 1
                                        }
                                        var vmap = HashMap.with_capacity(32)
                                        var splat_cache = HashMap.with_capacity(8)
                                        var cur_red = Vec[i64].with_capacity(nred)
                                        rk = 0
                                        while rk < nred { cur_red.push(red_init[rk]); rk += 1 }

                                        var ai: i64 = 0
                                        while ai < all_insts.len() {
                                            let siid = all_insts[ai]
                                            let cls = all_cls[ai]
                                            let sdst = m.in_dst[siid]
                                            let sop = m.in_op[siid]
                                            if cls == 3 {
                                                let smask = mir_op_vreg_mask(sop)
                                                lk = 0
                                                while lk < w {
                                                    let nd = mir_new_vreg(mut m, m.in_ty[siid])
                                                    let na = if (smask & 1) != 0 && m.in_a[siid] >= 0 { lane_map.get_or((m.in_a[siid] << 2) | lk, m.in_a[siid]) } else { m.in_a[siid] }
                                                    let nb = if (smask & 2) != 0 && m.in_b[siid] >= 0 { lane_map.get_or((m.in_b[siid] << 2) | lk, m.in_b[siid]) } else { m.in_b[siid] }
                                                    let nc = if (smask & 4) != 0 && m.in_c[siid] >= 0 { lane_map.get_or((m.in_c[siid] << 2) | lk, m.in_c[siid]) } else { m.in_c[siid] }
                                                    let _ = mir_emit(mut m, v_bb, sop, m.in_ty[siid], m.in_sub[siid], nd, na, nb, nc, m.in_imm[siid])
                                                    lane_map.insert((sdst << 2) | lk, nd)
                                                    lk += 1
                                                }
                                            } else if cls == 4 {
                                                var fl = Vec[i64].with_capacity(w)
                                                lk = 0
                                                while lk < w {
                                                    let sa = lane_map.get_or((m.in_a[siid] << 2) | lk, m.in_a[siid])
                                                    let fv = mir_new_vreg(mut m, MT_F64)
                                                    let _ = mir_emit(mut m, v_bb, MOP_I64_TO_F64, MT_F64, 0, fv, sa, -1, -1, 0)
                                                    fl.push(fv)
                                                    lk += 1
                                                }
                                                let pv = autovec_f64_emit_pack(mut m, v_bb, vty, vsub, fl)
                                                vmap.insert(sdst, pv)
                                            } else if cls == 5 {
                                                let lb = m.in_a[siid]
                                                let lidx = m.in_b[siid]
                                                let idx0 = lane_map.get_or((lidx << 2), lidx)
                                                let dv = mir_new_vreg(mut m, vty)
                                                if mir_is_const_i64(m, idx0) && mir_is_disp32(mir_const_i64_val(m, idx0) * 8) {
                                                    let _ = mir_emit(mut m, v_bb, MOP_VLOAD, vty, vsub, dv, lb, -1, -1, mir_const_i64_val(m, idx0) * 8)
                                                } else {
                                                    let ptr = mir_new_vreg(mut m, MT_PTR)
                                                    let _ = mir_emit(mut m, v_bb, MOP_LEA, MT_PTR, 0, ptr, lb, idx0, 8, 0)
                                                    let _ = mir_emit(mut m, v_bb, MOP_VLOAD, vty, vsub, dv, ptr, -1, -1, 0)
                                                }
                                                vmap.insert(sdst, dv)
                                            } else if cls == 6 {
                                                let vop = autovec_f64_map_vop(sop)
                                                let va_vec = autovec_f64_get_vec(mut m, v_bb, vty, vsub, m.in_a[siid], mut vmap, mut splat_cache)
                                                let is_un = sop == MOP_FSQRT || sop == MOP_FABS
                                                let vb_vec = if is_un { -1 } else {
                                                    autovec_f64_get_vec(mut m, v_bb, vty, vsub, m.in_b[siid], mut vmap, mut splat_cache)
                                                }
                                                let dv = mir_new_vreg(mut m, vty)
                                                let _ = mir_emit(mut m, v_bb, vop, vty, vsub, dv, va_vec, vb_vec, -1, 0)
                                                vmap.insert(sdst, dv)
                                            } else if cls == 7 {
                                                // Find reduction index
                                                var ri: i64 = 0
                                                while ri < nred && red_upd_iid[ri] != siid { ri += 1 }
                                                let tv_vec = autovec_f64_get_vec(mut m, v_bb, vty, vsub, red_term[ri], mut vmap, mut splat_cache)
                                                var acc = cur_red[ri]
                                                lk = 0
                                                while lk < w {
                                                    let ex = mir_new_vreg(mut m, MT_F64)
                                                    let _ = mir_emit(mut m, v_bb, MOP_VEXTRACT, MT_F64, vsub, ex, tv_vec, -1, -1, lk)
                                                    let nacc = mir_new_vreg(mut m, MT_F64)
                                                    let _ = mir_emit(mut m, v_bb, red_op[ri], MT_F64, 0, nacc, acc, ex, -1, 0)
                                                    acc = nacc
                                                    lk += 1
                                                }
                                                cur_red[ri] = acc
                                            } else if cls == 8 {
                                                let sb = m.in_a[siid]
                                                let sidx = m.in_b[siid]
                                                let sv_vec = autovec_f64_get_vec(mut m, v_bb, vty, vsub, m.in_c[siid], mut vmap, mut splat_cache)
                                                let idx0 = lane_map.get_or((sidx << 2), sidx)
                                                if mir_is_const_i64(m, idx0) && mir_is_disp32(mir_const_i64_val(m, idx0) * 8) {
                                                    let _ = mir_emit(mut m, v_bb, MOP_VSTORE, MT_VOID, vsub, -1, sb, sv_vec, -1, mir_const_i64_val(m, idx0) * 8)
                                                } else {
                                                    let ptr = mir_new_vreg(mut m, MT_PTR)
                                                    let _ = mir_emit(mut m, v_bb, MOP_LEA, MT_PTR, 0, ptr, sb, idx0, 8, 0)
                                                    let _ = mir_emit(mut m, v_bb, MOP_VSTORE, MT_VOID, vsub, -1, ptr, sv_vec, -1, 0)
                                                }
                                            }
                                            ai += 1
                                        }

                                        let iv_after = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, v_bb, MOP_CONST_I64, MT_I64, 0, iv_after, -1, -1, -1, init_c + w)
                                        let _ = mir_emit(mut m, v_bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, hdr)

                                        // Rewire hdr PHIs from pre_bb to v_bb
                                        let _ = phi_remove_pred_inst(mut m, iv_phi, pre_bb)
                                        phi_add_entry_inst(mut m, iv_phi, v_bb, iv_after)
                                        rk = 0
                                        while rk < nred {
                                            let _ = phi_remove_pred_inst(mut m, red_phis[rk], pre_bb)
                                            phi_add_entry_inst(mut m, red_phis[rk], v_bb, cur_red[rk])
                                            rk += 1
                                        }
                                        vectorized += 1
                                    } else if !is_const_bounds || const_trip >= 4 {
                                        // General 4-wide (`f64x4`) guarded vector loop!
                                        let w: i64 = 4
                                        let vty = MT_V256
                                        let vsub = VSUB_F64X4

                                        let v_g0 = mir_add_bb(mut m, fid)
                                        let _ = mir_redirect_term(mut m, pre_bb, hdr, v_g0)
                                        done_hdrs.insert(hdr, 1)

                                        var fail_bbs = Vec[i64].with_capacity(12)
                                        var gcur = v_g0
                                        let c0 = mir_new_vreg(mut m, MT_I64)
                                        let c4 = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, gcur, MOP_CONST_I64, MT_I64, 0, c0, -1, -1, -1, 0)
                                        let _ = mir_emit(mut m, gcur, MOP_CONST_I64, MT_I64, 0, c4, -1, -1, -1, 4)

                                        // 1. iv_init >= 0
                                        let g1 = mir_add_bb(mut m, fid)
                                        fail_bbs.push(gcur)
                                        let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, iv_init, c0, -1, mir_pack_bb_pair(g1, hdr))
                                        gcur = g1

                                        // 2. limit_v > iv_init && (limit_v - iv_init) >= 4
                                        let g2 = mir_add_bb(mut m, fid)
                                        fail_bbs.push(gcur)
                                        let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SGT, -1, limit_v, iv_init, -1, mir_pack_bb_pair(g2, hdr))
                                        gcur = g2

                                        let cnt_v = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, gcur, MOP_SUB, MT_I64, 0, cnt_v, limit_v, iv_init, -1, 0)
                                        let g3 = mir_add_bb(mut m, fid)
                                        fail_bbs.push(gcur)
                                        let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, cnt_v, c4, -1, mir_pack_bb_pair(g3, hdr))
                                        gcur = g3

                                        // 3. Hoist loop-invariant Vec header loads (now safe: loop executes >= 4 iters!)
                                        var hdr_remap = HashMap.with_capacity(8)
                                        var hli: i64 = 0
                                        while hli < inv_hdr_iids.len() {
                                            let hiid = inv_hdr_iids[hli]
                                            if m.in_imm[hiid] == 8 {
                                                let hv = mir_new_vreg(mut m, m.in_ty[hiid])
                                                let _ = mir_emit(mut m, gcur, MOP_LOAD, m.in_ty[hiid], MW_I64, hv, m.in_a[hiid], -1, -1, 8)
                                                hdr_remap.insert(m.in_dst[hiid], hv)
                                            }
                                            hli += 1
                                        }

                                        // 4. Overflow-free bounds guards
                                        ci = 0
                                        while ci < bchk_len.len() {
                                            let bln = hdr_remap.get_or(bchk_len[ci], bchk_len[ci])
                                            let off = bchk_off[ci]
                                            let gn0 = mir_add_bb(mut m, fid)
                                            fail_bbs.push(gcur)
                                            let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, bln, c0, -1, mir_pack_bb_pair(gn0, hdr))
                                            gcur = gn0
                                            if off >= 0 {
                                                let gno = mir_add_bb(mut m, fid)
                                                fail_bbs.push(gcur)
                                                let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, off, c0, -1, mir_pack_bb_pair(gno, hdr))
                                                gcur = gno
                                                let gn1 = mir_add_bb(mut m, fid)
                                                fail_bbs.push(gcur)
                                                let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SLE, -1, off, bln, -1, mir_pack_bb_pair(gn1, hdr))
                                                gcur = gn1
                                                let slack = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit(mut m, gcur, MOP_SUB, MT_I64, 0, slack, bln, off, -1, 0)
                                                let gn2 = mir_add_bb(mut m, fid)
                                                fail_bbs.push(gcur)
                                                let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SLE, -1, limit_v, slack, -1, mir_pack_bb_pair(gn2, hdr))
                                                gcur = gn2
                                            } else {
                                                let gn1 = mir_add_bb(mut m, fid)
                                                fail_bbs.push(gcur)
                                                let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SLE, -1, limit_v, bln, -1, mir_pack_bb_pair(gn1, hdr))
                                                gcur = gn1
                                            }
                                            ci += 1
                                        }

                                        // Load Vec data pointers (`disp == 0`) now that bounds checks succeeded
                                        hli = 0
                                        while hli < inv_hdr_iids.len() {
                                            let hiid = inv_hdr_iids[hli]
                                            if m.in_imm[hiid] == 0 {
                                                let hv = mir_new_vreg(mut m, m.in_ty[hiid])
                                                let _ = mir_emit(mut m, gcur, MOP_LOAD, m.in_ty[hiid], MW_I64, hv, m.in_a[hiid], -1, -1, 0)
                                                hdr_remap.insert(m.in_dst[hiid], hv)
                                            }
                                            hli += 1
                                        }

                                        // 5. Runtime non-aliasing checks (if any)
                                        if alias_b1.len() > 0 {
                                            let c3 = mir_new_vreg(mut m, MT_I64)
                                            let _ = mir_emit(mut m, gcur, MOP_CONST_I64, MT_I64, 0, c3, -1, -1, -1, 3)
                                            let byte_len = mir_new_vreg(mut m, MT_I64)
                                            let _ = mir_emit(mut m, gcur, MOP_SHL, MT_I64, 0, byte_len, cnt_v, c3, -1, 0)
                                            var api: i64 = 0
                                            while api < alias_b1.len() {
                                                let b1 = hdr_remap.get_or(alias_b1[api], alias_b1[api])
                                                let o1 = alias_o1[api]
                                                let b2 = hdr_remap.get_or(alias_b2[api], alias_b2[api])
                                                let o2 = alias_o2[api]
                                                var i1 = iv_init
                                                if o1 >= 0 {
                                                    i1 = mir_new_vreg(mut m, MT_I64)
                                                    let _ = mir_emit(mut m, gcur, MOP_ADD, MT_I64, 0, i1, o1, iv_init, -1, 0)
                                                }
                                                var i2 = iv_init
                                                if o2 >= 0 {
                                                    i2 = mir_new_vreg(mut m, MT_I64)
                                                    let _ = mir_emit(mut m, gcur, MOP_ADD, MT_I64, 0, i2, o2, iv_init, -1, 0)
                                                }
                                                let p1 = mir_new_vreg(mut m, MT_PTR)
                                                let p2 = mir_new_vreg(mut m, MT_PTR)
                                                let _ = mir_emit(mut m, gcur, MOP_LEA, MT_PTR, 0, p1, b1, i1, 8, 0)
                                                let _ = mir_emit(mut m, gcur, MOP_LEA, MT_PTR, 0, p2, b2, i2, 8, 0)
                                                let d12 = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit(mut m, gcur, MOP_SUB, MT_I64, 0, d12, p1, p2, -1, 0)
                                                let ga1 = mir_add_bb(mut m, fid)
                                                let ga2 = mir_add_bb(mut m, fid)
                                                let gnext = mir_add_bb(mut m, fid)
                                                let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_EQ, -1, d12, c0, -1, mir_pack_bb_pair(gnext, ga1))
                                                fail_bbs.push(ga1)
                                                let _ = mir_emit(mut m, ga1, MOP_BR_ICMP, MT_VOID, CC_UGE, -1, d12, byte_len, -1, mir_pack_bb_pair(ga2, hdr))
                                                let d21 = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit(mut m, ga2, MOP_SUB, MT_I64, 0, d21, p2, p1, -1, 0)
                                                fail_bbs.push(ga2)
                                                let _ = mir_emit(mut m, ga2, MOP_BR_ICMP, MT_VOID, CC_UGE, -1, d21, byte_len, -1, mir_pack_bb_pair(gnext, hdr))
                                                gcur = gnext
                                                api += 1
                                            }
                                        }

                                        // 6. v_prep -> v4_hdr -> v4_body -> v4_hdr -> hdr
                                        let v_prep = gcur
                                        let v4_hdr = mir_add_bb(mut m, fid)
                                        let v4_body = mir_add_bb(mut m, fid)
                                        done_hdrs.insert(v4_hdr, 1)

                                        let cm4 = mir_new_vreg(mut m, MT_I64)
                                        let c1 = mir_new_vreg(mut m, MT_I64)
                                        let c2 = mir_new_vreg(mut m, MT_I64)
                                        let c3v = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, cm4, -1, -1, -1, -4)
                                        let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, c1, -1, -1, -1, 1)
                                        let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, c2, -1, -1, -1, 2)
                                        let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, c3v, -1, -1, -1, 3)
                                        let cnt4 = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, v_prep, MOP_AND, MT_I64, 0, cnt4, cnt_v, cm4, -1, 0)
                                        let v_end = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, v_prep, MOP_ADD, MT_I64, 0, v_end, iv_init, cnt4, -1, 0)

                                        // Prepare v4_hdr PHIs
                                        let v_iv = mir_new_vreg(mut m, MT_I64)
                                        let v_iv_nxt = mir_new_vreg(mut m, MT_I64)
                                        var v_red = Vec[i64].with_capacity(nred)
                                        var v_red_nxt = Vec[i64].with_capacity(nred)
                                        rk = 0
                                        while rk < nred {
                                            v_red.push(mir_new_vreg(mut m, MT_F64))
                                            v_red_nxt.push(-1)
                                            rk += 1
                                        }

                                        // Emit v4_body
                                        var lane_map = HashMap.with_capacity(32)
                                        lane_map.insert((iv_v << 2), v_iv)
                                        let iv_p1 = mir_new_vreg(mut m, MT_I64)
                                        let iv_p2 = mir_new_vreg(mut m, MT_I64)
                                        let iv_p3 = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, v4_body, MOP_ADD, MT_I64, 0, iv_p1, v_iv, c1, -1, 0)
                                        let _ = mir_emit(mut m, v4_body, MOP_ADD, MT_I64, 0, iv_p2, v_iv, c2, -1, 0)
                                        let _ = mir_emit(mut m, v4_body, MOP_ADD, MT_I64, 0, iv_p3, v_iv, c3v, -1, 0)
                                        lane_map.insert((iv_v << 2) | 1, iv_p1)
                                        lane_map.insert((iv_v << 2) | 2, iv_p2)
                                        lane_map.insert((iv_v << 2) | 3, iv_p3)

                                        var vmap = HashMap.with_capacity(32)
                                        var splat_cache = HashMap.with_capacity(8)

                                        var ai: i64 = 0
                                        while ai < all_insts.len() {
                                            let siid = all_insts[ai]
                                            let cls = all_cls[ai]
                                            let sdst = m.in_dst[siid]
                                            let sop = m.in_op[siid]
                                            if cls == 3 {
                                                let smask = mir_op_vreg_mask(sop)
                                                var lk: i64 = 0
                                                while lk < w {
                                                    let nd = mir_new_vreg(mut m, m.in_ty[siid])
                                                    let na = if (smask & 1) != 0 && m.in_a[siid] >= 0 { lane_map.get_or((m.in_a[siid] << 2) | lk, m.in_a[siid]) } else { m.in_a[siid] }
                                                    let nb = if (smask & 2) != 0 && m.in_b[siid] >= 0 { lane_map.get_or((m.in_b[siid] << 2) | lk, m.in_b[siid]) } else { m.in_b[siid] }
                                                    let nc = if (smask & 4) != 0 && m.in_c[siid] >= 0 { lane_map.get_or((m.in_c[siid] << 2) | lk, m.in_c[siid]) } else { m.in_c[siid] }
                                                    let _ = mir_emit(mut m, v4_body, sop, m.in_ty[siid], m.in_sub[siid], nd, na, nb, nc, m.in_imm[siid])
                                                    lane_map.insert((sdst << 2) | lk, nd)
                                                    lk += 1
                                                }
                                            } else if cls == 4 {
                                                var fl = Vec[i64].with_capacity(w)
                                                var lk: i64 = 0
                                                while lk < w {
                                                    let sa = lane_map.get_or((m.in_a[siid] << 2) | lk, m.in_a[siid])
                                                    let fv = mir_new_vreg(mut m, MT_F64)
                                                    let _ = mir_emit(mut m, v4_body, MOP_I64_TO_F64, MT_F64, 0, fv, sa, -1, -1, 0)
                                                    fl.push(fv)
                                                    lk += 1
                                                }
                                                let pv = autovec_f64_emit_pack(mut m, v4_body, vty, vsub, fl)
                                                vmap.insert(sdst, pv)
                                            } else if cls == 5 {
                                                let lb = hdr_remap.get_or(m.in_a[siid], m.in_a[siid])
                                                let lidx = m.in_b[siid]
                                                let idx0 = lane_map.get_or((lidx << 2), lidx)
                                                let ptr = mir_new_vreg(mut m, MT_PTR)
                                                let _ = mir_emit(mut m, v4_body, MOP_LEA, MT_PTR, 0, ptr, lb, idx0, 8, 0)
                                                let dv = mir_new_vreg(mut m, vty)
                                                let _ = mir_emit(mut m, v4_body, MOP_VLOAD, vty, vsub, dv, ptr, -1, -1, 0)
                                                vmap.insert(sdst, dv)
                                            } else if cls == 6 {
                                                let vop = autovec_f64_map_vop(sop)
                                                let va_vec = autovec_f64_get_vec(mut m, v_prep, vty, vsub, m.in_a[siid], mut vmap, mut splat_cache)
                                                let is_un = sop == MOP_FSQRT || sop == MOP_FABS
                                                let vb_vec = if is_un { -1 } else {
                                                    autovec_f64_get_vec(mut m, v_prep, vty, vsub, m.in_b[siid], mut vmap, mut splat_cache)
                                                }
                                                let dv = mir_new_vreg(mut m, vty)
                                                let _ = mir_emit(mut m, v4_body, vop, vty, vsub, dv, va_vec, vb_vec, -1, 0)
                                                vmap.insert(sdst, dv)
                                            } else if cls == 7 {
                                                var ri: i64 = 0
                                                while ri < nred && red_upd_iid[ri] != siid { ri += 1 }
                                                let tv_vec = autovec_f64_get_vec(mut m, v_prep, vty, vsub, red_term[ri], mut vmap, mut splat_cache)
                                                var acc = v_red[ri]
                                                var lk: i64 = 0
                                                while lk < w {
                                                    let ex = mir_new_vreg(mut m, MT_F64)
                                                    let _ = mir_emit(mut m, v4_body, MOP_VEXTRACT, MT_F64, vsub, ex, tv_vec, -1, -1, lk)
                                                    let nacc = mir_new_vreg(mut m, MT_F64)
                                                    let _ = mir_emit(mut m, v4_body, red_op[ri], MT_F64, 0, nacc, acc, ex, -1, 0)
                                                    acc = nacc
                                                    lk += 1
                                                }
                                                v_red_nxt[ri] = acc
                                            } else if cls == 8 {
                                                let sb = hdr_remap.get_or(m.in_a[siid], m.in_a[siid])
                                                let sidx = m.in_b[siid]
                                                let sv_vec = autovec_f64_get_vec(mut m, v_prep, vty, vsub, m.in_c[siid], mut vmap, mut splat_cache)
                                                let idx0 = lane_map.get_or((sidx << 2), sidx)
                                                let ptr = mir_new_vreg(mut m, MT_PTR)
                                                let _ = mir_emit(mut m, v4_body, MOP_LEA, MT_PTR, 0, ptr, sb, idx0, 8, 0)
                                                let _ = mir_emit(mut m, v4_body, MOP_VSTORE, MT_VOID, vsub, -1, ptr, sv_vec, -1, 0)
                                            }
                                            ai += 1
                                        }

                                        let _ = mir_emit(mut m, v4_body, MOP_ADD, MT_I64, 0, v_iv_nxt, v_iv, c4, -1, 0)
                                        let _ = mir_emit(mut m, v4_body, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, v4_hdr)

                                        // Finish v_prep -> v4_hdr (after all splats emitted in v_prep!)
                                        let _ = mir_emit(mut m, v_prep, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, v4_hdr)

                                        // Emit v4_hdr PHIs and branch
                                        var bbs4 = Vec[i64].with_capacity(2)
                                        bbs4.push(v_prep); bbs4.push(v4_body)
                                        var vivs = Vec[i64].with_capacity(2)
                                        vivs.push(iv_init); vivs.push(v_iv_nxt)
                                        let _ = mir_emit_phi(mut m, v4_hdr, MT_I64, v_iv, bbs4, vivs)
                                        rk = 0
                                        while rk < nred {
                                            var vrvals = Vec[i64].with_capacity(2)
                                            vrvals.push(red_init[rk]); vrvals.push(v_red_nxt[rk])
                                            let _ = mir_emit_phi(mut m, v4_hdr, MT_F64, v_red[rk], bbs4, vrvals)
                                            rk += 1
                                        }
                                        let _ = mir_emit(mut m, v4_hdr, MOP_BR_ICMP, MT_VOID, CC_SLT, -1, v_iv, v_end, -1, mir_pack_bb_pair(v4_body, hdr))

                                        // Rewire scalar hdr PHIs from pre_bb to {fail_bbs..., v4_hdr}
                                        let _ = phi_remove_pred_inst(mut m, iv_phi, pre_bb)
                                        var fi: i64 = 0
                                        while fi < fail_bbs.len() {
                                            phi_add_entry_inst(mut m, iv_phi, fail_bbs[fi], iv_init)
                                            fi += 1
                                        }
                                        phi_add_entry_inst(mut m, iv_phi, v4_hdr, v_iv)
                                        rk = 0
                                        while rk < nred {
                                            let _ = phi_remove_pred_inst(mut m, red_phis[rk], pre_bb)
                                            fi = 0
                                            while fi < fail_bbs.len() {
                                                phi_add_entry_inst(mut m, red_phis[rk], fail_bbs[fi], red_init[rk])
                                                fi += 1
                                            }
                                            phi_add_entry_inst(mut m, red_phis[rk], v4_hdr, v_red[rk])
                                            rk += 1
                                        }
                                        vectorized += 1
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        r += 1
    }

    vectorized
}

pub fn opt_full_unroll_small(mut m: MirMod, fid: i64, max_passes: i64, outer_only: bool) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var total_unrolled: i64 = 0

    var pass: i64 = 0
    while pass < max_passes {
        pass += 1
        let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
        let n_rpo = cfg.n_rpo
        if n_rpo <= 2 { break }

        var did_one = false
        var r: i64 = 1
        while r < n_rpo && !did_one {
            let hdr = cfg.rpo[r]
            if cfg.is_loop_hdr[r] != 0 && cfg.pred_len[r] == 2 {
                let hterm = m.bb_last[hdr]
                if hterm >= 0 && m.in_op[hterm] == MOP_BR_ICMP &&
                   (m.in_sub[hterm] == CC_SLT || m.in_sub[hterm] == CC_SLE)
                {
                    let ps = cfg.pred_start[r]
                    var pre_r: i64 = -1
                    var latch_r: i64 = -1
                    var pk: i64 = 0
                    while pk < 2 {
                        let u = cfg.preds[ps + pk]
                        if mir_dominates(cfg, r, u) { latch_r = u } else { pre_r = u }
                        pk += 1
                    }
                    if pre_r >= 0 && latch_r >= 0 {
                        let pre_bb = cfg.rpo[pre_r]
                        let latch_bb = cfg.rpo[latch_r]
                        // Header must contain ONLY 2-entry PHIs before `hterm`
                        var only_phis = true
                        var phis = Vec[i64].with_capacity(8)
                        var piid = m.bb_first[hdr]
                        while piid >= 0 && piid != hterm {
                            if m.in_op[piid] != MOP_PHI || m.in_aux_len[piid] != 2 {
                                only_phis = false
                                break
                            }
                            phis.push(piid)
                            piid = m.in_next[piid]
                        }
                        if only_phis && phis.len() >= 1 && phis.len() <= 8 {
                            let cmp_a = m.in_a[hterm]
                            let cmp_b = m.in_b[hterm]
                            var iv_idx: i64 = -1
                            var k: i64 = 0
                            while k < phis.len() {
                                if m.in_dst[phis[k]] == cmp_a { iv_idx = k; break }
                                k += 1
                            }
                            if iv_idx >= 0 && mir_is_const_i64(m, cmp_b) {
                                let iv_v = m.in_dst[phis[iv_idx]]
                                let init_v = phi_find_val(m, phis[iv_idx], pre_bb)
                                let next_v = phi_find_val(m, phis[iv_idx], latch_bb)
                                if mir_is_const_i64(m, init_v) && next_v >= 0 && m.vreg_def[next_v] >= 0 {
                                    let dn = m.vreg_def[next_v]
                                    let step_is_one = m.in_dead[dn] == 0 && m.in_op[dn] == MOP_ADD && (
                                        (m.in_a[dn] == iv_v && mir_is_const_i64(m, m.in_b[dn]) && mir_const_i64_val(m, m.in_b[dn]) == 1) ||
                                        (m.in_b[dn] == iv_v && mir_is_const_i64(m, m.in_a[dn]) && mir_const_i64_val(m, m.in_a[dn]) == 1)
                                    )
                                    let init_c = mir_const_i64_val(m, init_v)
                                    let lim_c = mir_const_i64_val(m, cmp_b)
                                    let trip = if m.in_sub[hterm] == CC_SLT { lim_c - init_c } else { lim_c - init_c + 1 }
                                    let body0 = mir_unpack_true_bb(m.in_imm[hterm])
                                    let exit_bb = mir_unpack_false_bb(m.in_imm[hterm])
                                    if step_is_one && trip >= 1 && trip <= 8 &&
                                       body0 != hdr && exit_bb != hdr && body0 != exit_bb
                                    {
                                        // Collect natural loop body via reverse DFS from latch_r
                                        var in_loop = Vec[i64].zeroed(n_rpo)
                                        var work = Vec[i64].with_capacity(16)
                                        in_loop[r] = 1
                                        if in_loop[latch_r] == 0 {
                                            in_loop[latch_r] = 1
                                            work.push(latch_r)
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

                                        let b0_r = cfg.bb_to_rpo.get_or(body0, -1)
                                        let ex_r = cfg.bb_to_rpo.get_or(exit_bb, -1)
                                        var body_rpos = Vec[i64].with_capacity(8)
                                        var body_defs = HashMap.with_capacity(32)
                                        var n_insts: i64 = 0
                                        var has_inner_loop = false
                                        var ok = b0_r > 0 && in_loop[b0_r] != 0 && ex_r >= 0 && in_loop[ex_r] == 0

                                        var lr: i64 = 0
                                        while lr < n_rpo && ok {
                                            if in_loop[lr] != 0 && lr != r {
                                                if cfg.is_loop_hdr[lr] != 0 { has_inner_loop = true }
                                                if !mir_dominates(cfg, r, lr) { ok = false; break }
                                                // All preds of body block must be in loop
                                                let lps = cfg.pred_start[lr]
                                                let lpl = cfg.pred_len[lr]
                                                var lk: i64 = 0
                                                while lk < lpl {
                                                    if in_loop[cfg.preds[lps + lk]] == 0 { ok = false; break }
                                                    lk += 1
                                                }
                                                if !ok { break }
                                                body_rpos.push(lr)
                                                let b = cfg.rpo[lr]
                                                var iid = m.bb_first[b]
                                                while iid >= 0 {
                                                    let op = m.in_op[iid]
                                                    if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT ||
                                                       op == MOP_TAILCALL || op == MOP_TAILCALL_IND || op == MOP_SYSCALL ||
                                                       op == MOP_ALLOCA || op == MOP_TRAP || op == MOP_UNREACHABLE || op == MOP_RET
                                                    {
                                                        ok = false
                                                        break
                                                    }
                                                    if m.in_dst[iid] >= 0 {
                                                        body_defs.insert(m.in_dst[iid], 1)
                                                    }
                                                    n_insts += 1
                                                    iid = m.in_next[iid]
                                                }
                                                if !ok { break }
                                                // Verify all successors stay inside loop, and only latch_r jumps to hdr
                                                let bt = m.bb_last[b]
                                                if bt < 0 { ok = false; break }
                                                let btop = m.in_op[bt]
                                                if btop == MOP_JMP {
                                                    let tgt = m.in_imm[bt]
                                                    let tr = cfg.bb_to_rpo.get_or(tgt, -1)
                                                    if tr < 0 || in_loop[tr] == 0 { ok = false; break }
                                                    if tgt == hdr && lr != latch_r { ok = false; break }
                                                } else if btop == MOP_BR {
                                                    let tr = cfg.bb_to_rpo.get_or(m.in_b[bt], -1)
                                                    let fr = cfg.bb_to_rpo.get_or(m.in_c[bt], -1)
                                                    if tr <= 0 || fr <= 0 || in_loop[tr] == 0 || in_loop[fr] == 0 ||
                                                       m.in_b[bt] == hdr || m.in_c[bt] == hdr
                                                    {
                                                        ok = false; break
                                                    }
                                                } else if btop == MOP_BR_ICMP {
                                                    let tb = mir_unpack_true_bb(m.in_imm[bt])
                                                    let fb = mir_unpack_false_bb(m.in_imm[bt])
                                                    let tr = cfg.bb_to_rpo.get_or(tb, -1)
                                                    let fr = cfg.bb_to_rpo.get_or(fb, -1)
                                                    if tr <= 0 || fr <= 0 || in_loop[tr] == 0 || in_loop[fr] == 0 ||
                                                       tb == hdr || fb == hdr
                                                    {
                                                        ok = false; break
                                                    }
                                                } else {
                                                    ok = false; break
                                                }
                                            }
                                            lr += 1
                                        }

                                        let lt = m.bb_last[latch_bb]
                                        if ok && (lt < 0 || m.in_op[lt] != MOP_JMP || m.in_imm[lt] != hdr) {
                                            ok = false
                                        }
                                        if ok && outer_only && !has_inner_loop {
                                            ok = false
                                        }
                                        if ok && (body_rpos.len() == 0 || n_insts == 0 || n_insts > 80 || n_insts * trip > 400) {
                                            ok = false
                                        }

                                        // Verify no body-defined vreg is used outside `in_loop`
                                        if ok {
                                            var ur: i64 = 0
                                            while ur < n_rpo && ok {
                                                if in_loop[ur] == 0 {
                                                    var ui = m.bb_first[cfg.rpo[ur]]
                                                    while ui >= 0 {
                                                        let uop = m.in_op[ui]
                                                        let umask = mir_op_vreg_mask(uop)
                                                        if (umask & 1) != 0 && body_defs.contains(m.in_a[ui]) { ok = false; break }
                                                        if (umask & 2) != 0 && body_defs.contains(m.in_b[ui]) { ok = false; break }
                                                        if (umask & 4) != 0 && body_defs.contains(m.in_c[ui]) { ok = false; break }
                                                        if (umask & 8) != 0 {
                                                            let ast = m.in_aux_start[ui]
                                                            let aln = m.in_aux_len[ui]
                                                            var ak: i64 = 0
                                                            while ak < aln {
                                                                let av = if uop == MOP_PHI { m.aux_b[ast + ak] } else { m.aux_a[ast + ak] }
                                                                if body_defs.contains(av) { ok = false; break }
                                                                ak += 1
                                                            }
                                                        }
                                                        ui = m.in_next[ui]
                                                    }
                                                }
                                                ur += 1
                                            }
                                        }

                                        if ok {
                                            let nphis = phis.len()
                                            var cur_phi_v = Vec[i64].with_capacity(nphis)
                                            k = 0
                                            while k < nphis {
                                                cur_phi_v.push(phi_find_val(m, phis[k], pre_bb))
                                                k += 1
                                            }

                                            var prev_pred_bb = pre_bb
                                            var prev_latch_clone: i64 = -1
                                            var first_entry_bb: i64 = -1
                                            var bb_map = HashMap.with_capacity(body_rpos.len() * 2 + 2)
                                            var vreg_map = HashMap.with_capacity(n_insts * 2 + 8)
                                            let target_depth = m.bb_loop_depth[pre_bb]

                                            var it: i64 = 0
                                            while it < trip {
                                                bb_map.clear()
                                                vreg_map.clear()
                                                bb_map.insert(hdr, prev_pred_bb)

                                                // Allocate fresh BBs for this iteration
                                                var bi: i64 = 0
                                                while bi < body_rpos.len() {
                                                    let old_bb = cfg.rpo[body_rpos[bi]]
                                                    let new_bb = mir_add_bb(mut m, fid)
                                                    m.bb_loop_depth[new_bb] = target_depth
                                                    bb_map.insert(old_bb, new_bb)
                                                    bi += 1
                                                }

                                                let it_entry = bb_map.get_or(body0, -1)
                                                if it == 0 {
                                                    first_entry_bb = it_entry
                                                } else {
                                                    let plt = m.bb_last[prev_latch_clone]
                                                    m.in_imm[plt] = it_entry
                                                }

                                                // Map header PHIs to current values & pre-allocate body vregs
                                                k = 0
                                                while k < nphis {
                                                    vreg_map.insert(m.in_dst[phis[k]], cur_phi_v[k])
                                                    k += 1
                                                }
                                                bi = 0
                                                while bi < body_rpos.len() {
                                                    let old_bb = cfg.rpo[body_rpos[bi]]
                                                    var oi = m.bb_first[old_bb]
                                                    while oi >= 0 {
                                                        let odst = m.in_dst[oi]
                                                        if odst >= 0 {
                                                            let nv = mir_new_vreg(mut m, m.vreg_ty[odst])
                                                            vreg_map.insert(odst, nv)
                                                        }
                                                        oi = m.in_next[oi]
                                                    }
                                                    bi += 1
                                                }

                                                // Clone all instructions in body_rpos
                                                bi = 0
                                                while bi < body_rpos.len() {
                                                    let old_bb = cfg.rpo[body_rpos[bi]]
                                                    let new_bb = bb_map.get_or(old_bb, -1)
                                                    var oi = m.bb_first[old_bb]
                                                    while oi >= 0 {
                                                        let sop = m.in_op[oi]
                                                        let sty = m.in_ty[oi]
                                                        let ssub = m.in_sub[oi]
                                                        let odst = m.in_dst[oi]
                                                        let ndst = if odst >= 0 { unroll_remap(vreg_map, odst) } else { -1 }
                                                        if sop == MOP_PHI {
                                                            let ast = m.in_aux_start[oi]
                                                            let aln = m.in_aux_len[oi]
                                                            var pbbs = Vec[i64].with_capacity(aln)
                                                            var pvals = Vec[i64].with_capacity(aln)
                                                            var ak: i64 = 0
                                                            while ak < aln {
                                                                pbbs.push(full_unroll_remap_bb(bb_map, m.aux_a[ast + ak]))
                                                                pvals.push(unroll_remap(vreg_map, m.aux_b[ast + ak]))
                                                                ak += 1
                                                            }
                                                            let _ = mir_emit_phi(mut m, new_bb, sty, ndst, pbbs, pvals)
                                                        } else if sop == MOP_JMP {
                                                            let tgt = m.in_imm[oi]
                                                            let ntgt = if tgt == hdr { exit_bb } else { full_unroll_remap_bb(bb_map, tgt) }
                                                            let _ = mir_emit(mut m, new_bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, ntgt)
                                                        } else if sop == MOP_BR {
                                                            let na = unroll_remap(vreg_map, m.in_a[oi])
                                                            let ntb = full_unroll_remap_bb(bb_map, m.in_b[oi])
                                                            let nfb = full_unroll_remap_bb(bb_map, m.in_c[oi])
                                                            let _ = mir_emit(mut m, new_bb, MOP_BR, MT_VOID, ssub, -1, na, ntb, nfb, 0)
                                                        } else if sop == MOP_BR_ICMP {
                                                            let na = unroll_remap(vreg_map, m.in_a[oi])
                                                            let nb = unroll_remap(vreg_map, m.in_b[oi])
                                                            let ntb = full_unroll_remap_bb(bb_map, mir_unpack_true_bb(m.in_imm[oi]))
                                                            let nfb = full_unroll_remap_bb(bb_map, mir_unpack_false_bb(m.in_imm[oi]))
                                                            let _ = mir_emit(mut m, new_bb, MOP_BR_ICMP, MT_VOID, ssub, -1, na, nb, m.in_c[oi], mir_pack_bb_pair(ntb, nfb))
                                                        } else {
                                                            let smask = mir_op_vreg_mask(sop)
                                                            let na = if (smask & 1) != 0 { unroll_remap(vreg_map, m.in_a[oi]) } else { m.in_a[oi] }
                                                            let nb = if (smask & 2) != 0 { unroll_remap(vreg_map, m.in_b[oi]) } else { m.in_b[oi] }
                                                            let nc = if (smask & 4) != 0 { unroll_remap(vreg_map, m.in_c[oi]) } else { m.in_c[oi] }
                                                            let _ = mir_emit(mut m, new_bb, sop, sty, ssub, ndst, na, nb, nc, m.in_imm[oi])
                                                        }
                                                        oi = m.in_next[oi]
                                                    }
                                                    bi += 1
                                                }

                                                // Advance cur_phi_v via latch incoming values
                                                var next_phi_v = Vec[i64].with_capacity(nphis)
                                                k = 0
                                                while k < nphis {
                                                    let bval = phi_find_val(m, phis[k], latch_bb)
                                                    next_phi_v.push(unroll_remap(vreg_map, bval))
                                                    k += 1
                                                }
                                                cur_phi_v = next_phi_v
                                                prev_latch_clone = bb_map.get_or(latch_bb, -1)
                                                prev_pred_bb = prev_latch_clone
                                                it += 1
                                            }

                                            // Wire pre_bb -> first_entry_bb, exit_bb PHIs, and external uses of hdr PHIs
                                            let _ = mir_redirect_term(mut m, pre_bb, hdr, first_entry_bb)
                                            phi_replace_pred(mut m, exit_bb, hdr, prev_latch_clone)
                                            var umap = HashMap.with_capacity(nphis * 2)
                                            k = 0
                                            while k < nphis {
                                                let pd = m.in_dst[phis[k]]
                                                if pd >= 0 { umap_merge(mut umap, pd, cur_phi_v[k]) }
                                                k += 1
                                            }
                                            // Kill old loop blocks before applying umap
                                            mir_mark_bb_dead(mut m, hdr)
                                            var bi: i64 = 0
                                            while bi < body_rpos.len() {
                                                mir_mark_bb_dead(mut m, cfg.rpo[body_rpos[bi]])
                                                bi += 1
                                            }
                                            mir_apply_umap(mut m, fid, mut umap)
                                            let _ = opt_sccp(mut m, fid)
                                            let _ = opt_cfg_simplify(mut m, fid)
                                            total_unrolled += 1
                                            did_one = true
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            r += 1
        }
        if !did_one { break }
    }
    total_unrolled
}

fn slp_is_fresh_alloc(m: MirMod, v: i64) -> bool {
    if v < 0 || v >= m.vreg_def.len() { return false }
    let d = m.vreg_def[v]
    if d < 0 || m.in_dead[d] != 0 { return false }
    let op = m.in_op[d]
    if op == MOP_ALLOCA { return true }
    if op == MOP_CALL {
        let tgt = m.in_imm[d]
        if tgt >= 0 && tgt < m.fn_names.len() {
            let nm = m.fn_names.get(tgt)
            if str.ends_with(nm, "grace_alloc") || str.ends_with(nm, "grace_calloc") ||
               str.ends_with(nm, "rt_alloc_large")
            {
                return true
            }
        }
    }
    false
}

fn slp_is_hoistable_pure(op: i64) -> bool {
    op == MOP_FADD || op == MOP_FSUB || op == MOP_FMUL || op == MOP_FFMA || op == MOP_FNEG || op == MOP_FABS ||
    op == MOP_I64_TO_F64 || op == MOP_ADD || op == MOP_SUB || op == MOP_MUL ||
    op == MOP_ASHR || op == MOP_LSHR || op == MOP_SHL || op == MOP_AND || op == MOP_OR ||
    op == MOP_XOR || op == MOP_LEA || op == MOP_CONST_I64 || op == MOP_CONST_F64 || op == MOP_COPY
}

fn slp_load_safe_across_writes(m: MirMod, bb_insts: Vec[i64], anchor_pos: i64, ld_pos: i64, ld_iid: i64) -> bool {
    let lb = m.in_a[ld_iid]
    let ld_disp = m.in_imm[ld_iid]
    let ld_is8 = m.in_op[ld_iid] == MOP_LOAD && (m.in_sub[ld_iid] == MW_F64 || m.in_sub[ld_iid] == MW_I64)
    let lb_fresh = slp_is_fresh_alloc(m, lb)
    var p = anchor_pos
    while p < ld_pos {
        let wi = bb_insts[p]
        let wop = m.in_op[wi]
        if licm_writes_memory(wop) {
            if wop != MOP_STORE && wop != MOP_STORE_IDX && wop != MOP_VSTORE { return false }
            let wb = m.in_a[wi]
            if lb == wb {
                if !ld_is8 || wop != MOP_STORE { return false }
                let wsub = m.in_sub[wi]
                if wsub != MW_F64 && wsub != MW_I64 { return false }
                let wd = m.in_imm[wi]
                if !(ld_disp >= wd + 8 || wd >= ld_disp + 8) { return false }
            } else {
                if !(lb_fresh && slp_is_fresh_alloc(m, wb)) { return false }
            }
        }
        p += 1
    }
    true
}

fn slp_emit_pack2_before(mut m: MirMod, before_iid: i64, v0: i64, v1: i64) -> i64 {
    let s0 = mir_new_vreg(mut m, MT_V128)
    let _ = mir_emit_before(mut m, before_iid, MOP_VSPLAT, MT_V128, VSUB_F64X2, s0, v0, -1, -1, 0)
    if v0 == v1 { return s0 }
    let s1 = mir_new_vreg(mut m, MT_V128)
    let _ = mir_emit_before(mut m, before_iid, MOP_VINSERT, MT_V128, VSUB_F64X2, s1, s0, v1, -1, 1)
    s1
}

/// 2-wide (`f64x2`) SLP pairing for independent `num / (d * sqrt(d))` and
/// `num / sqrt(d)` scalar chains in hot basic blocks. Clones the small scalar
/// slice computing the second lane's `d` right before the first lane's `sqrt`,
/// keeping only 1 extracted scalar live across the intervening instructions so
/// XMM register pressure stays minimal while halving hardware `sqrt`+`div` latency.
pub fn opt_slp_f64_pair(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    // Fast pre-check: requires >= 2 f64 FDIVs and >= 1 FSQRT in live blocks
    var n_fdiv: i64 = 0
    var n_fsqrt: i64 = 0
    var pbb = m.fn_bb_first[fid]
    while pbb >= 0 {
        if m.bb_dead[pbb] == 0 {
            var pi = m.bb_first[pbb]
            while pi >= 0 {
                let op = m.in_op[pi]
                if op == MOP_FDIV && m.in_ty[pi] == MT_F64 { n_fdiv += 1 }
                else if op == MOP_FSQRT { n_fsqrt += 1 }
                pi = m.in_next[pi]
            }
        }
        pbb = m.bb_fn_next[pbb]
    }
    if n_fdiv < 2 || n_fsqrt < 1 { return 0 }

    let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
    let n_rpo = cfg.n_rpo
    if n_rpo == 0 { return 0 }

    // Count vreg uses in a compact function-local map (zero module-sized allocation!)
    var use_cnt = HashMap.with_capacity(128)
    var r: i64 = 0
    while r < n_rpo {
        var iid = m.bb_first[cfg.rpo[r]]
        while iid >= 0 {
            let op = m.in_op[iid]
            let mask = mir_op_vreg_mask(op)
            if (mask & 1) != 0 && m.in_a[iid] >= 0 {
                let v = m.in_a[iid]
                use_cnt.insert(v, use_cnt.get_or(v, 0) + 1)
            }
            if (mask & 2) != 0 && m.in_b[iid] >= 0 {
                let v = m.in_b[iid]
                use_cnt.insert(v, use_cnt.get_or(v, 0) + 1)
            }
            if (mask & 4) != 0 && m.in_c[iid] >= 0 {
                let v = m.in_c[iid]
                use_cnt.insert(v, use_cnt.get_or(v, 0) + 1)
            }
            if (mask & 8) != 0 {
                let ast = m.in_aux_start[iid]
                let aln = m.in_aux_len[iid]
                var ak: i64 = 0
                while ak < aln {
                    let av = if op == MOP_PHI { m.aux_b[ast + ak] } else { m.aux_a[ast + ak] }
                    if av >= 0 { use_cnt.insert(av, use_cnt.get_or(av, 0) + 1) }
                    ak += 1
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    var total_vec: i64 = 0
    var made_copy = false

    r = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        if cfg.loop_depth[r] > 0 {
            var b_iter: i64 = 0
            while b_iter < 4 {
                b_iter += 1
                var bb_insts = Vec[i64].with_capacity(64)
                var iid_pos = HashMap.with_capacity(64)
                var iid = m.bb_first[bb]
                while iid >= 0 {
                    iid_pos.insert(iid, bb_insts.len())
                    bb_insts.push(iid)
                    iid = m.in_next[iid]
                }

                var c_root = Vec[i64].with_capacity(8)
                var c_kind = Vec[i64].with_capacity(8) // 2: num/(d*sqrt(d)), 1: num/sqrt(d)
                var c_num  = Vec[i64].with_capacity(8)
                var c_dv   = Vec[i64].with_capacity(8)
                var c_aux1 = Vec[i64].with_capacity(8)
                var c_aux2 = Vec[i64].with_capacity(8)

                var pi: i64 = 0
                while pi < bb_insts.len() {
                    let ci = bb_insts[pi]
                    if m.in_op[ci] == MOP_FDIV && m.in_ty[ci] == MT_F64 && m.in_dst[ci] >= 0 {
                        let num_v = m.in_a[ci]
                        let den_v = m.in_b[ci]
                        var kind: i64 = 0
                        var dv = den_v
                        var a1: i64 = -1
                        var a2: i64 = -1
                        if den_v >= 0 && use_cnt.get_or(den_v, 0) == 1 {
                            let dd = m.vreg_def[den_v]
                            if dd >= 0 && m.in_dead[dd] == 0 && m.in_bb[dd] == bb {
                                if m.in_op[dd] == MOP_FSQRT {
                                    kind = 1
                                    dv = m.in_a[dd]
                                    a1 = dd
                                } else if m.in_op[dd] == MOP_FMUL {
                                    let ma = m.in_a[dd]
                                    let mb = m.in_b[dd]
                                    if mb >= 0 && use_cnt.get_or(mb, 0) == 1 &&
                                       m.vreg_def[mb] >= 0 && m.in_bb[m.vreg_def[mb]] == bb &&
                                       m.in_op[m.vreg_def[mb]] == MOP_FSQRT && m.in_a[m.vreg_def[mb]] == ma
                                    {
                                        kind = 2
                                        dv = ma
                                        a1 = dd
                                        a2 = m.vreg_def[mb]
                                    } else if ma >= 0 && use_cnt.get_or(ma, 0) == 1 &&
                                       m.vreg_def[ma] >= 0 && m.in_bb[m.vreg_def[ma]] == bb &&
                                       m.in_op[m.vreg_def[ma]] == MOP_FSQRT && m.in_a[m.vreg_def[ma]] == mb
                                    {
                                        kind = 2
                                        dv = mb
                                        a1 = dd
                                        a2 = m.vreg_def[ma]
                                    }
                                }
                            }
                        }
                        if kind >= 1 {
                            c_root.push(ci)
                            c_kind.push(kind)
                            c_num.push(num_v)
                            c_dv.push(dv)
                            c_aux1.push(a1)
                            c_aux2.push(a2)
                        }
                    }
                    pi += 1
                }

                let nc = c_root.len()
                if nc < 2 { break }

                var did_pair = false
                var ci0: i64 = 0
                while ci0 < nc && !did_pair {
                    let k0 = c_kind[ci0]
                    let anchor_iid = if k0 == 2 { c_aux2[ci0] } else { c_aux1[ci0] }
                    let anchor_pos = iid_pos.get_or(anchor_iid, -1)
                    if anchor_pos < 0 { ci0 += 1; continue }

                    var blocked = HashMap.with_capacity(8)
                    blocked.insert(c_root[ci0], 1)
                    if c_aux1[ci0] >= 0 { blocked.insert(c_aux1[ci0], 1) }
                    if c_aux2[ci0] >= 0 { blocked.insert(c_aux2[ci0], 1) }

                    var ck = ci0 + 1
                    while ck < nc && !did_pair {
                        if c_kind[ck] == k0 {
                            var slice_set = HashMap.with_capacity(24)
                            var slice_cnt: i64 = 0
                            var wq = Vec[i64].with_capacity(24)
                            wq.push(c_dv[ck])
                            wq.push(c_num[ck])
                            var ok = true
                            var wi: i64 = 0
                            while wi < wq.len() && ok {
                                let v = wq[wi]
                                wi += 1
                                if v < 0 || v >= m.vreg_def.len() { continue }
                                let vd = m.vreg_def[v]
                                if vd < 0 || m.in_dead[vd] != 0 || m.in_bb[vd] != bb { continue }
                                let vpos = iid_pos.get_or(vd, -1)
                                if vpos < 0 || vpos < anchor_pos { continue }
                                if blocked.contains(vd) { ok = false; break }
                                if slice_set.contains(vd) { continue }
                                let vop = m.in_op[vd]
                                if slp_is_hoistable_pure(vop) {
                                    // ok
                                } else if vop == MOP_LOAD {
                                    if !slp_load_safe_across_writes(m, bb_insts, anchor_pos, vpos, vd) {
                                        ok = false; break
                                    }
                                } else {
                                    ok = false; break
                                }
                                slice_set.insert(vd, 1)
                                slice_cnt += 1
                                if slice_cnt > 18 { ok = false; break }
                                let vmask = mir_op_vreg_mask(vop)
                                if (vmask & 1) != 0 && m.in_a[vd] >= 0 { wq.push(m.in_a[vd]) }
                                if (vmask & 2) != 0 && m.in_b[vd] >= 0 { wq.push(m.in_b[vd]) }
                                if (vmask & 4) != 0 && m.in_c[vd] >= 0 { wq.push(m.in_c[vd]) }
                            }

                            if ok {
                                // Clone `slice_set` in ascending program order right before `anchor_iid`
                                // so intermediate scalars (`dx, dy, dz`) don't stay live across intervening code.
                                var vmap = HashMap.with_capacity(slice_cnt * 2 + 4)
                                var si: i64 = anchor_pos + 1
                                while si < bb_insts.len() {
                                    let s_iid = bb_insts[si]
                                    if slice_set.contains(s_iid) {
                                        let sop = m.in_op[s_iid]
                                        let smask = mir_op_vreg_mask(sop)
                                        let na = if (smask & 1) != 0 && m.in_a[s_iid] >= 0 { vmap.get_or(m.in_a[s_iid], m.in_a[s_iid]) } else { m.in_a[s_iid] }
                                        let nb = if (smask & 2) != 0 && m.in_b[s_iid] >= 0 { vmap.get_or(m.in_b[s_iid], m.in_b[s_iid]) } else { m.in_b[s_iid] }
                                        let nc2 = if (smask & 4) != 0 && m.in_c[s_iid] >= 0 { vmap.get_or(m.in_c[s_iid], m.in_c[s_iid]) } else { m.in_c[s_iid] }
                                        let odst = m.in_dst[s_iid]
                                        let ndst = if odst >= 0 { mir_new_vreg(mut m, m.in_ty[s_iid]) } else { -1 }
                                        let _ = mir_emit_before(mut m, anchor_iid, sop, m.in_ty[s_iid], m.in_sub[s_iid], ndst, na, nb, nc2, m.in_imm[s_iid])
                                        if odst >= 0 { vmap.insert(odst, ndst) }
                                    }
                                    si += 1
                                }

                                let dv1 = vmap.get_or(c_dv[ck], c_dv[ck])
                                let num1 = vmap.get_or(c_num[ck], c_num[ck])
                                let vd = slp_emit_pack2_before(mut m, anchor_iid, c_dv[ci0], dv1)
                                let vnum = slp_emit_pack2_before(mut m, anchor_iid, c_num[ci0], num1)
                                let vs = mir_new_vreg(mut m, MT_V128)
                                let _ = mir_emit_before(mut m, anchor_iid, MOP_VSQRT, MT_V128, VSUB_F64X2, vs, vd, -1, -1, 0)
                                var vden = vs
                                if k0 == 2 {
                                    let vm = mir_new_vreg(mut m, MT_V128)
                                    let _ = mir_emit_before(mut m, anchor_iid, MOP_VMUL, MT_V128, VSUB_F64X2, vm, vd, vs, -1, 0)
                                    vden = vm
                                }
                                let vr = mir_new_vreg(mut m, MT_V128)
                                let _ = mir_emit_before(mut m, anchor_iid, MOP_VDIV, MT_V128, VSUB_F64X2, vr, vnum, vden, -1, 0)
                                let ev0 = mir_new_vreg(mut m, MT_F64)
                                let _ = mir_emit_before(mut m, anchor_iid, MOP_VEXTRACT, MT_F64, VSUB_F64X2, ev0, vr, -1, -1, 0)
                                let ev1 = mir_new_vreg(mut m, MT_F64)
                                let _ = mir_emit_before(mut m, anchor_iid, MOP_VEXTRACT, MT_F64, VSUB_F64X2, ev1, vr, -1, -1, 1)

                                ic_to_copy(mut m, c_root[ci0], ev0)
                                ic_to_copy(mut m, c_root[ck], ev1)
                                made_copy = true
                                total_vec += 1
                                did_pair = true
                            }
                        }
                        ck += 1
                    }
                    ci0 += 1
                }
                if !did_pair { break }
            }
        }
        r += 1
    }

    if made_copy {
        let _ = opt_copy_prop(mut m, fid)
    }
    total_vec
}

pub fn opt_loop_unroll(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
    let n_rpo = cfg.n_rpo
    if n_rpo <= 2 { return 0 }

    var done_hdrs = HashMap.with_capacity(8)
    var unrolled: i64 = 0

    var r: i64 = 1
    while r < n_rpo {
        let hdr = cfg.rpo[r]
        if cfg.is_loop_hdr[r] != 0 && !done_hdrs.contains(hdr) && cfg.pred_len[r] == 2 {
            let term = m.bb_last[hdr]
            if term >= 0 && m.in_op[term] == MOP_BR_ICMP {
                // Header must contain ONLY MOP_PHI nodes before `term`
                var only_phis = true
                var phis = Vec[i64].with_capacity(4)
                var piid = m.bb_first[hdr]
                while piid >= 0 && piid != term {
                    if m.in_op[piid] != MOP_PHI || m.in_aux_len[piid] != 2 {
                        only_phis = false
                        break
                    }
                    phis.push(piid)
                    piid = m.in_next[piid]
                }

                if only_phis && phis.len() >= 1 && phis.len() <= 6 {
                    let tbb = mir_unpack_true_bb(m.in_imm[term])
                    let fbb = mir_unpack_false_bb(m.in_imm[term])
                    let cc = m.in_sub[term]
                    // Determine which successor is the single-block loop body
                    var body: i64 = -1
                    var exit_bb: i64 = -1
                    var cont_cc: i64 = cc
                    let tr = cfg.bb_to_rpo.get_or(tbb, -1)
                    let fr = cfg.bb_to_rpo.get_or(fbb, -1)
                    if tr > 0 && cfg.pred_len[tr] == 1 && tbb != hdr {
                        let bt = m.bb_last[tbb]
                        if bt >= 0 && m.in_op[bt] == MOP_JMP && m.in_imm[bt] == hdr {
                            body = tbb
                            exit_bb = fbb
                            cont_cc = cc
                        }
                    }
                    if body < 0 && fr > 0 && cfg.pred_len[fr] == 1 && fbb != hdr {
                        let bt = m.bb_last[fbb]
                        if bt >= 0 && m.in_op[bt] == MOP_JMP && m.in_imm[bt] == hdr {
                            body = fbb
                            exit_bb = tbb
                            cont_cc = mir_cc_invert(cc)
                        }
                    }

                    if body >= 0 && exit_bb >= 0 && exit_bb != hdr && exit_bb != body {
                        // Find outside predecessor `pre_bb`
                        let ps = cfg.pred_start[r]
                        let p0 = cfg.rpo[cfg.preds[ps]]
                        let p1 = cfg.rpo[cfg.preds[ps + 1]]
                        let pre_bb = if p0 == body { p1 } else if p1 == body { p0 } else { -1 }

                        // Verify body has 2..8 pure cheap instructions (and no PHIs)
                        var body_insts = Vec[i64].with_capacity(8)
                        var body_ok = pre_bb >= 0
                        let bterm = m.bb_last[body]
                        var bi = m.bb_first[body]
                        while bi >= 0 && bi != bterm && body_ok {
                            let bop = m.in_op[bi]
                            if bop == MOP_PHI || !ifc_is_cheap_pure(bop) {
                                body_ok = false
                                break
                            }
                            body_insts.push(bi)
                            if body_insts.len() > 8 { body_ok = false; break }
                            bi = m.in_next[bi]
                        }

                        if body_ok && body_insts.len() >= 2 {
                            // Verify `term` compares an induction PHI `iv` against a constant bound
                            let cmp_a = m.in_a[term]
                            let cmp_b = m.in_b[term]
                            var iv_phi_idx: i64 = -1
                            var k: i64 = 0
                            while k < phis.len() {
                                if m.in_dst[phis[k]] == cmp_a {
                                    iv_phi_idx = k
                                    break
                                }
                                k += 1
                            }

                            if iv_phi_idx >= 0 && mir_is_const_i64(m, cmp_b) {
                                let iv_v = m.in_dst[phis[iv_phi_idx]]
                                let iv_next = phi_find_val(m, phis[iv_phi_idx], body)
                                let lim = mir_const_i64_val(m, cmp_b)
                                var step: i64 = 0
                                if iv_next >= 0 && m.vreg_def[iv_next] >= 0 {
                                    let dn = m.vreg_def[iv_next]
                                    if m.in_dead[dn] == 0 && m.in_a[dn] == iv_v && mir_is_const_i64(m, m.in_b[dn]) {
                                        let sc = mir_const_i64_val(m, m.in_b[dn])
                                        if m.in_op[dn] == MOP_SUB && sc == 1 { step = -1 }
                                        else if m.in_op[dn] == MOP_ADD && sc == 1 { step = 1 }
                                        else if m.in_op[dn] == MOP_ADD && sc == -1 { step = -1 }
                                    }
                                }

                                let uf = if body_insts.len() <= 5 { 16 } else { 8 }
                                var fast_lim: i64 = 0
                                var can_unroll = false
                                if step == -1 && cont_cc == CC_SGT && lim <= 1000000000000000 {
                                    fast_lim = lim + (uf - 1)
                                    can_unroll = true
                                } else if step == -1 && cont_cc == CC_SGE && lim <= 1000000000000000 {
                                    fast_lim = lim + (uf - 1)
                                    can_unroll = true
                                } else if step == 1 && cont_cc == CC_SLT && lim >= -1000000000000000 {
                                    fast_lim = lim - (uf - 1)
                                    can_unroll = true
                                }

                                // Ensure no body instruction uses values outside `hdr` PHIs unless loop-invariant
                                // (automatically true since body has single pred `hdr`!)
                                // Also ensure no body vreg is used outside `body` except as a PHI input of `hdr`!
                                if can_unroll {
                                    var pre_term = m.bb_last[pre_bb]
                                    if pre_term >= 0 {
                                        let uf_hdr = mir_add_bb(mut m, fid)
                                        let uf_body = mir_add_bb(mut m, fid)
                                        done_hdrs.insert(hdr, 1)
                                        done_hdrs.insert(uf_hdr, 1)

                                        // Redirect `pre_bb -> hdr` to `pre_bb -> uf_hdr`
                                        let _ = mir_redirect_term(mut m, pre_bb, hdr, uf_hdr)

                                        let nphis = phis.len()
                                        var uf_phi_v = Vec[i64].with_capacity(nphis)
                                        var cur_v = Vec[i64].with_capacity(nphis)
                                        k = 0
                                        while k < nphis {
                                            let pty = m.in_ty[phis[k]]
                                            let uv = mir_new_vreg(mut m, pty)
                                            uf_phi_v.push(uv)
                                            cur_v.push(uv)
                                            k += 1
                                        }

                                        // Clone `body` `uf` times inside `uf_body`
                                        var vmap = HashMap.with_capacity(32)
                                        var step_i: i64 = 0
                                        while step_i < uf {
                                            vmap.clear()
                                            k = 0
                                            while k < nphis {
                                                vmap.insert(m.in_dst[phis[k]], cur_v[k])
                                                k += 1
                                            }
                                            var bi_idx: i64 = 0
                                            while bi_idx < body_insts.len() {
                                                let src_iid = body_insts[bi_idx]
                                                let sop = m.in_op[src_iid]
                                                let sty = m.in_ty[src_iid]
                                                let ssub = m.in_sub[src_iid]
                                                let sdst = m.in_dst[src_iid]
                                                let ndst = if sdst >= 0 { mir_new_vreg(mut m, sty) } else { -1 }
                                                let smask = mir_op_vreg_mask(sop)
                                                let na = if (smask & 1) != 0 { unroll_remap(vmap, m.in_a[src_iid]) } else { m.in_a[src_iid] }
                                                let nb = if (smask & 2) != 0 { unroll_remap(vmap, m.in_b[src_iid]) } else { m.in_b[src_iid] }
                                                let nc = if (smask & 4) != 0 { unroll_remap(vmap, m.in_c[src_iid]) } else { m.in_c[src_iid] }
                                                let _ = mir_emit(mut m, uf_body, sop, sty, ssub, ndst, na, nb, nc, m.in_imm[src_iid])
                                                if sdst >= 0 { vmap.insert(sdst, ndst) }
                                                bi_idx += 1
                                            }
                                            // Advance cur_v using the `body` PHI incoming values
                                            var next_v = Vec[i64].with_capacity(nphis)
                                            k = 0
                                            while k < nphis {
                                                let bval = phi_find_val(m, phis[k], body)
                                                next_v.push(unroll_remap(vmap, bval))
                                                k += 1
                                            }
                                            cur_v = next_v
                                            step_i += 1
                                        }
                                        let _ = mir_emit(mut m, uf_body, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, uf_hdr)

                                        // Emit `uf_hdr` PHIs and fast-loop branch
                                        k = 0
                                        while k < nphis {
                                            let p_init = phi_find_val(m, phis[k], pre_bb)
                                            var pbbs = Vec[i64].with_capacity(2)
                                            var pvals = Vec[i64].with_capacity(2)
                                            pbbs.push(pre_bb); pbbs.push(uf_body)
                                            pvals.push(p_init); pvals.push(cur_v[k])
                                            let _ = mir_emit_phi(mut m, uf_hdr, m.in_ty[phis[k]], uf_phi_v[k], pbbs, pvals)
                                            // Update scalar `hdr` PHI: `pre_bb` -> `uf_hdr` with `uf_phi_v[k]`
                                            let _ = phi_remove_pred_inst(mut m, phis[k], pre_bb)
                                            phi_add_entry_inst(mut m, phis[k], uf_hdr, uf_phi_v[k])
                                            k += 1
                                        }
                                        let flim_v = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, uf_hdr, MOP_CONST_I64, MT_I64, 0, flim_v, -1, -1, -1, fast_lim)
                                        let _ = mir_emit(mut m, uf_hdr, MOP_BR_ICMP, MT_VOID, cont_cc, -1, uf_phi_v[iv_phi_idx], flim_v, -1, mir_pack_bb_pair(uf_body, hdr))
                                        unrolled += 1
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        r += 1
    }

    unrolled
}

// ===========================================================================
// 18. Pass 17: 4-Accumulator AVX2 Auto-Vectorization of Linear Sums
//     (`opt_autovec_reduce`)
// ===========================================================================

/// Auto-vectorizes tight `for i in start..limit { acc += base[i] }` (`i64`) loops
/// into a 16-element/iteration 4-accumulator `i64x4` (`vpaddq ymm0..ymm3`) loop
/// with horizontal reduction into the original scalar cleanup loop.
pub fn opt_autovec_reduce(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
    let n_rpo = cfg.n_rpo
    if n_rpo <= 2 { return 0 }

    var vectorized: i64 = 0
    var done_hdrs = HashMap.with_capacity(4)
    var r: i64 = 1
    while r < n_rpo {
        let hdr = cfg.rpo[r]
        if cfg.is_loop_hdr[r] != 0 && !done_hdrs.contains(hdr) && cfg.pred_len[r] == 2 {
            let term = m.bb_last[hdr]
            if term >= 0 && m.in_op[term] == MOP_BR_ICMP && m.in_sub[term] == CC_SLT {
                let p0_iid = m.bb_first[hdr]
                let p1_iid = if p0_iid >= 0 { m.in_next[p0_iid] } else { -1 }
                if p0_iid >= 0 && p1_iid >= 0 && m.in_op[p0_iid] == MOP_PHI &&
                   m.in_op[p1_iid] == MOP_PHI && m.in_next[p1_iid] == term &&
                   m.in_aux_len[p0_iid] == 2 && m.in_aux_len[p1_iid] == 2
                {
                    let tbb = mir_unpack_true_bb(m.in_imm[term])
                    let fbb = mir_unpack_false_bb(m.in_imm[term])
                    let tr = cfg.bb_to_rpo.get_or(tbb, -1)
                    if tr > 0 && cfg.pred_len[tr] == 1 && tbb != hdr && fbb != hdr && fbb != tbb {
                        let bterm = m.bb_last[tbb]
                        if bterm >= 0 && m.in_op[bterm] == MOP_JMP && m.in_imm[bterm] == hdr {
                            let cmp_i = m.in_a[term]
                            let limit = m.in_b[term]
                            var iv_phi: i64 = -1
                            var acc_phi: i64 = -1
                            if m.in_dst[p0_iid] == cmp_i {
                                iv_phi = p0_iid
                                acc_phi = p1_iid
                            } else if m.in_dst[p1_iid] == cmp_i {
                                iv_phi = p1_iid
                                acc_phi = p0_iid
                            }

                            if iv_phi >= 0 && acc_phi >= 0 && m.in_ty[acc_phi] == MT_I64 {
                                let iv_v = m.in_dst[iv_phi]
                                let acc_v = m.in_dst[acc_phi]
                                let iv_next = phi_find_val(m, iv_phi, tbb)
                                let acc_next = phi_find_val(m, acc_phi, tbb)
                                // Body must be exactly 3 insts: LOAD_IDX, ADD(acc, ld), ADD(i, 1)
                                let bi0 = m.bb_first[tbb]
                                let bi1 = if bi0 >= 0 { m.in_next[bi0] } else { -1 }
                                let bi2 = if bi1 >= 0 { m.in_next[bi1] } else { -1 }
                                if bi0 >= 0 && bi1 >= 0 && bi2 >= 0 && m.in_next[bi2] == bterm {
                                    var ld_iid: i64 = -1
                                    var add_acc_iid: i64 = -1
                                    var add_iv_iid: i64 = -1
                                    var scan = bi0
                                    while scan != bterm {
                                        let sop = m.in_op[scan]
                                        if sop == MOP_LOAD_IDX && m.in_sub[scan] == MW_I64 &&
                                           m.in_b[scan] == iv_v && m.in_c[scan] == 8 && m.in_imm[scan] == 0
                                        {
                                            ld_iid = scan
                                        } else if sop == MOP_ADD && m.in_dst[scan] == acc_next {
                                            add_acc_iid = scan
                                        } else if sop == MOP_ADD && m.in_dst[scan] == iv_next &&
                                                  m.in_a[scan] == iv_v && mir_is_const_i64(m, m.in_b[scan]) &&
                                                  mir_const_i64_val(m, m.in_b[scan]) == 1
                                        {
                                            add_iv_iid = scan
                                        }
                                        scan = m.in_next[scan]
                                    }

                                    if ld_iid >= 0 && add_acc_iid >= 0 && add_iv_iid >= 0 {
                                        let ld_v = m.in_dst[ld_iid]
                                        let acc_ok =
                                            (m.in_a[add_acc_iid] == acc_v && m.in_b[add_acc_iid] == ld_v) ||
                                            (m.in_b[add_acc_iid] == acc_v && m.in_a[add_acc_iid] == ld_v)
                                        let base = m.in_a[ld_iid]
                                        let empty_map = HashMap.new()
                                        let inv_ok = licm_vreg_is_inv(m, cfg, r, empty_map, base) &&
                                                     licm_vreg_is_inv(m, cfg, r, empty_map, limit)
                                        if acc_ok && inv_ok {
                                            let ps = cfg.pred_start[r]
                                            let pr0 = cfg.rpo[cfg.preds[ps]]
                                            let pr1 = cfg.rpo[cfg.preds[ps + 1]]
                                            let pre_bb = if pr0 == tbb { pr1 } else if pr1 == tbb { pr0 } else { -1 }
                                            if pre_bb >= 0 {
                                                let i_init = phi_find_val(m, iv_phi, pre_bb)
                                                let acc_init = phi_find_val(m, acc_phi, pre_bb)
                                                if !mir_known_small_nonneg(m, i_init, 4) {
                                                    r += 1
                                                    continue
                                                }

                                                let v_guard = mir_add_bb(mut m, fid)
                                                let v_prep = mir_add_bb(mut m, fid)
                                                let v_hdr = mir_add_bb(mut m, fid)
                                                let v_body = mir_add_bb(mut m, fid)
                                                let v_red = mir_add_bb(mut m, fid)
                                                done_hdrs.insert(hdr, 1)
                                                done_hdrs.insert(v_hdr, 1)

                                                let _ = mir_redirect_term(mut m, pre_bb, hdr, v_guard)

                                                // v_guard: only enter vector loop when limit >= 16 (overflow-free `limit - 16`)
                                                let c16 = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit(mut m, v_guard, MOP_CONST_I64, MT_I64, 0, c16, -1, -1, -1, 16)
                                                let _ = mir_emit(mut m, v_guard, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, limit, c16, -1, mir_pack_bb_pair(v_prep, hdr))

                                                // v_prep: compute v_lim = limit - 16 and zero i64x4 splat
                                                let v_lim = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit(mut m, v_prep, MOP_SUB, MT_I64, 0, v_lim, limit, c16, -1, 0)
                                                let z0 = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, z0, -1, -1, -1, 0)
                                                let vz = mir_new_vreg(mut m, MT_V256)
                                                let _ = mir_emit(mut m, v_prep, MOP_VSPLAT, MT_V256, VSUB_I64X4, vz, z0, -1, -1, 0)
                                                let _ = mir_emit(mut m, v_prep, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, v_hdr)

                                                // v_hdr PHIs
                                                let vi = mir_new_vreg(mut m, MT_I64)
                                                let v0 = mir_new_vreg(mut m, MT_V256)
                                                let v1 = mir_new_vreg(mut m, MT_V256)
                                                let v2 = mir_new_vreg(mut m, MT_V256)
                                                let v3 = mir_new_vreg(mut m, MT_V256)
                                                let vi_next = mir_new_vreg(mut m, MT_I64)
                                                let v0_next = mir_new_vreg(mut m, MT_V256)
                                                let v1_next = mir_new_vreg(mut m, MT_V256)
                                                let v2_next = mir_new_vreg(mut m, MT_V256)
                                                let v3_next = mir_new_vreg(mut m, MT_V256)

                                                var bbs_v = Vec[i64].with_capacity(2)
                                                bbs_v.push(v_prep); bbs_v.push(v_body)
                                                var v_i_vals = Vec[i64].with_capacity(2)
                                                v_i_vals.push(i_init); v_i_vals.push(vi_next)
                                                var v_0_vals = Vec[i64].with_capacity(2)
                                                v_0_vals.push(vz); v_0_vals.push(v0_next)
                                                var v_1_vals = Vec[i64].with_capacity(2)
                                                v_1_vals.push(vz); v_1_vals.push(v1_next)
                                                var v_2_vals = Vec[i64].with_capacity(2)
                                                v_2_vals.push(vz); v_2_vals.push(v2_next)
                                                var v_3_vals = Vec[i64].with_capacity(2)
                                                v_3_vals.push(vz); v_3_vals.push(v3_next)

                                                let _ = mir_emit_phi(mut m, v_hdr, MT_I64, vi, bbs_v, v_i_vals)
                                                let _ = mir_emit_phi(mut m, v_hdr, MT_V256, v0, bbs_v, v_0_vals)
                                                let _ = mir_emit_phi(mut m, v_hdr, MT_V256, v1, bbs_v, v_1_vals)
                                                let _ = mir_emit_phi(mut m, v_hdr, MT_V256, v2, bbs_v, v_2_vals)
                                                let _ = mir_emit_phi(mut m, v_hdr, MT_V256, v3, bbs_v, v_3_vals)
                                                let _ = mir_emit(mut m, v_hdr, MOP_BR_ICMP, MT_VOID, CC_SLE, -1, vi, v_lim, -1, mir_pack_bb_pair(v_body, v_red))

                                                // v_body: 4 x vload.i64x4 + 4 x vadd.i64x4 + vi += 16
                                                let ptr = mir_new_vreg(mut m, MT_PTR)
                                                let _ = mir_emit(mut m, v_body, MOP_LEA, MT_PTR, 0, ptr, base, vi, 8, 0)
                                                let l0 = mir_new_vreg(mut m, MT_V256)
                                                let _ = mir_emit(mut m, v_body, MOP_VLOAD, MT_V256, VSUB_I64X4, l0, ptr, -1, -1, 0)
                                                let _ = mir_emit(mut m, v_body, MOP_VADD, MT_V256, VSUB_I64X4, v0_next, v0, l0, -1, 0)
                                                let l1 = mir_new_vreg(mut m, MT_V256)
                                                let _ = mir_emit(mut m, v_body, MOP_VLOAD, MT_V256, VSUB_I64X4, l1, ptr, -1, -1, 32)
                                                let _ = mir_emit(mut m, v_body, MOP_VADD, MT_V256, VSUB_I64X4, v1_next, v1, l1, -1, 0)
                                                let l2 = mir_new_vreg(mut m, MT_V256)
                                                let _ = mir_emit(mut m, v_body, MOP_VLOAD, MT_V256, VSUB_I64X4, l2, ptr, -1, -1, 64)
                                                let _ = mir_emit(mut m, v_body, MOP_VADD, MT_V256, VSUB_I64X4, v2_next, v2, l2, -1, 0)
                                                let l3 = mir_new_vreg(mut m, MT_V256)
                                                let _ = mir_emit(mut m, v_body, MOP_VLOAD, MT_V256, VSUB_I64X4, l3, ptr, -1, -1, 96)
                                                let _ = mir_emit(mut m, v_body, MOP_VADD, MT_V256, VSUB_I64X4, v3_next, v3, l3, -1, 0)
                                                let _ = mir_emit(mut m, v_body, MOP_ADD, MT_I64, 0, vi_next, vi, c16, -1, 0)
                                                let _ = mir_emit(mut m, v_body, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, v_hdr)

                                                // v_red: horizontal sum into scalar `acc_after`
                                                let s01 = mir_new_vreg(mut m, MT_V256)
                                                let s23 = mir_new_vreg(mut m, MT_V256)
                                                let sall = mir_new_vreg(mut m, MT_V256)
                                                let rsum = mir_new_vreg(mut m, MT_I64)
                                                let acc_after = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit(mut m, v_red, MOP_VADD, MT_V256, VSUB_I64X4, s01, v0, v1, -1, 0)
                                                let _ = mir_emit(mut m, v_red, MOP_VADD, MT_V256, VSUB_I64X4, s23, v2, v3, -1, 0)
                                                let _ = mir_emit(mut m, v_red, MOP_VADD, MT_V256, VSUB_I64X4, sall, s01, s23, -1, 0)
                                                let _ = mir_emit(mut m, v_red, MOP_VREDUCE, MT_I64, VSUB_I64X4, rsum, sall, -1, -1, 0)
                                                let _ = mir_emit(mut m, v_red, MOP_ADD, MT_I64, 0, acc_after, acc_init, rsum, -1, 0)
                                                let _ = mir_emit(mut m, v_red, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, hdr)

                                                // Rewire scalar `hdr` PHIs from `pre_bb` to `{v_guard, v_red}`
                                                let _ = phi_remove_pred_inst(mut m, iv_phi, pre_bb)
                                                phi_add_entry_inst(mut m, iv_phi, v_guard, i_init)
                                                phi_add_entry_inst(mut m, iv_phi, v_red, vi)
                                                let _ = phi_remove_pred_inst(mut m, acc_phi, pre_bb)
                                                phi_add_entry_inst(mut m, acc_phi, v_guard, acc_init)
                                                phi_add_entry_inst(mut m, acc_phi, v_red, acc_after)

                                                vectorized += 1
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        r += 1
    }

    vectorized
}

// ===========================================================================
// 19. Pass 18: Affine Induction-Variable Strength Reduction (`opt_iv_sr`) &
//     Stack-Alloca `Vec.push` Header Scalar Promotion (`opt_vec_push_promote`)
// ===========================================================================

/// Replaces loop-body affine expressions `i * C + B` (where `i` is a +1 induction
/// variable, `C` is a constant, and `B` is loop-invariant) with a single additive
/// induction variable `iv = phi [pre: init*C + B, latch: iv + C]`.
pub fn opt_iv_sr(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
    let n_rpo = cfg.n_rpo
    if n_rpo <= 2 { return 0 }
    var changes: i64 = 0
    var made_copy = false

    var r: i64 = 1
    while r < n_rpo {
        let hdr = cfg.rpo[r]
        if cfg.is_loop_hdr[r] != 0 && cfg.pred_len[r] == 2 {
            // Collect exact natural loop blocks
            var in_loop = Vec[i64].zeroed(n_rpo)
            var work = Vec[i64].with_capacity(n_rpo)
            in_loop[r] = 1
            let ps = cfg.pred_start[r]
            var latch_r: i64 = -1
            var pre_r: i64 = -1
            var pk: i64 = 0
            while pk < 2 {
                let u = cfg.preds[ps + pk]
                if mir_dominates(cfg, r, u) {
                    latch_r = u
                    if in_loop[u] == 0 {
                        in_loop[u] = 1
                        work.push(u)
                    }
                } else {
                    pre_r = u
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

            if latch_r >= 0 && pre_r >= 0 {
                let pre_bb = cfg.rpo[pre_r]
                let latch_bb = cfg.rpo[latch_r]
                let pre_term = m.bb_last[pre_bb]
                let latch_term = m.bb_last[latch_bb]
                if pre_term >= 0 && m.in_op[pre_term] == MOP_JMP && m.in_imm[pre_term] == hdr &&
                   latch_term >= 0 && m.in_op[latch_term] == MOP_JMP && m.in_imm[latch_term] == hdr
                {
                    // Find a +1 induction variable PHI in `hdr`
                    var iv_v: i64 = -1
                    var iv_init: i64 = -1
                    var piid = m.bb_first[hdr]
                    while piid >= 0 && m.in_op[piid] == MOP_PHI {
                        let dst = m.in_dst[piid]
                        let lval = phi_find_val(m, piid, latch_bb)
                        if lval >= 0 && m.vreg_def[lval] >= 0 {
                            let dl = m.vreg_def[lval]
                            if m.in_dead[dl] == 0 && m.in_op[dl] == MOP_ADD &&
                               m.in_a[dl] == dst && mir_is_const_i64(m, m.in_b[dl]) &&
                               mir_const_i64_val(m, m.in_b[dl]) == 1
                            {
                                iv_v = dst
                                iv_init = phi_find_val(m, piid, pre_bb)
                                break
                            }
                        }
                        piid = m.in_next[piid]
                    }

                    if iv_v >= 0 && iv_init >= 0 {
                        let empty_map = HashMap.new()
                        // Scan loop blocks for `ADD(MUL(iv_v, C), B)` where `C` is const and `B` is invariant
                        var lr: i64 = 0
                        while lr < n_rpo {
                            if in_loop[lr] != 0 {
                                var iid = m.bb_first[cfg.rpo[lr]]
                                while iid >= 0 {
                                    if m.in_op[iid] == MOP_ADD && m.in_ty[iid] == MT_I64 {
                                        var mul_v = m.in_a[iid]
                                        var base_v = m.in_b[iid]
                                        var matched = false
                                        var stride: i64 = 0
                                        var side: i64 = 0
                                        while side < 2 && !matched {
                                            if mul_v >= 0 && m.vreg_def[mul_v] >= 0 &&
                                               licm_vreg_is_inv(m, cfg, r, empty_map, base_v)
                                            {
                                                let dm = m.vreg_def[mul_v]
                                                if m.in_dead[dm] == 0 && m.in_op[dm] == MOP_MUL &&
                                                   m.in_a[dm] == iv_v && mir_is_const_i64(m, m.in_b[dm])
                                                {
                                                    let c = mir_const_i64_val(m, m.in_b[dm])
                                                    if c != 0 && c != 1 {
                                                        stride = c
                                                        matched = true
                                                    }
                                                }
                                            }
                                            if !matched {
                                                let tmp = mul_v
                                                mul_v = base_v
                                                base_v = tmp
                                            }
                                            side += 1
                                        }
                                        if matched {
                                            // Compute initial value in `pre_bb`: `iv_init * stride + base_v`
                                            var sr_init: i64 = base_v
                                            if !(mir_is_const_i64(m, iv_init) && mir_const_i64_val(m, iv_init) == 0) {
                                                let cs = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit_before(mut m, pre_term, MOP_CONST_I64, MT_I64, 0, cs, -1, -1, -1, stride)
                                                let m0 = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit_before(mut m, pre_term, MOP_MUL, MT_I64, 0, m0, iv_init, cs, -1, 0)
                                                sr_init = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit_before(mut m, pre_term, MOP_ADD, MT_I64, 0, sr_init, m0, base_v, -1, 0)
                                            }
                                            let sr_phi = mir_new_vreg(mut m, MT_I64)
                                            let sr_c = mir_new_vreg(mut m, MT_I64)
                                            let sr_nxt = mir_new_vreg(mut m, MT_I64)
                                            let _ = mir_emit_before(mut m, latch_term, MOP_CONST_I64, MT_I64, 0, sr_c, -1, -1, -1, stride)
                                            let _ = mir_emit_before(mut m, latch_term, MOP_ADD, MT_I64, 0, sr_nxt, sr_phi, sr_c, -1, 0)
                                            var pbbs = Vec[i64].with_capacity(2)
                                            var pvals = Vec[i64].with_capacity(2)
                                            pbbs.push(pre_bb); pbbs.push(latch_bb)
                                            pvals.push(sr_init); pvals.push(sr_nxt)
                                            let _ = mir_emit_phi(mut m, hdr, MT_I64, sr_phi, pbbs, pvals)
                                            ic_to_copy(mut m, iid, sr_phi)
                                            made_copy = true
                                            changes += 1
                                        }
                                    }
                                    iid = m.in_next[iid]
                                }
                            }
                            lr += 1
                        }
                    }
                }
            }
        }
        r += 1
    }

    if made_copy {
        let _ = opt_copy_prop(mut m, fid)
    }
    changes
}

/// Returns an upper bound `ub` in `[0, 1_000_000_000_000]` if `0 <= v <= ub` is
/// dominatingly proven at `use_rpo`, or `-1` otherwise.
fn iv_proven_nonneg_ub(m: MirMod, cfg: MirCfg, v: i64, use_rpo: i64) -> i64 {
    if v < 0 || v >= m.vreg_def.len() { return -1 }
    let d = m.vreg_def[v]
    if d < 0 || m.in_dead[d] != 0 { return -1 }
    let op = m.in_op[d]
    if op == MOP_CONST_I64 {
        let c = m.in_imm[d]
        if c >= 0 && c <= 1000000000000 { return c }
        return -1
    }
    if op == MOP_AND && mir_is_const_i64(m, m.in_b[d]) {
        let mask = mir_const_i64_val(m, m.in_b[d])
        if mask >= 0 && mask <= 1000000000000 { return mask }
        return -1
    }
    if op == MOP_PHI {
        let bb = m.in_bb[d]
        let pr = cfg.bb_to_rpo.get_or(bb, -1)
        if pr > 0 && cfg.is_loop_hdr[pr] != 0 && cfg.pred_len[pr] == 2 {
            let ps = cfg.pred_start[pr]
            var pre_r: i64 = -1
            var latch_r: i64 = -1
            var pk: i64 = 0
            while pk < 2 {
                let u = cfg.preds[ps + pk]
                if mir_dominates(cfg, pr, u) { latch_r = u } else { pre_r = u }
                pk += 1
            }
            if pre_r >= 0 && latch_r >= 0 {
                let init_v = phi_find_val(m, d, cfg.rpo[pre_r])
                let latch_v = phi_find_val(m, d, cfg.rpo[latch_r])
                if mir_is_const_i64(m, init_v) && latch_v >= 0 && m.vreg_def[latch_v] >= 0 {
                    let init_c = mir_const_i64_val(m, init_v)
                    let dl = m.vreg_def[latch_v]
                    if init_c >= 0 && init_c <= 1000000000000 &&
                       m.in_dead[dl] == 0 && m.in_op[dl] == MOP_ADD &&
                       m.in_a[dl] == v && mir_is_const_i64(m, m.in_b[dl])
                    {
                        let step = mir_const_i64_val(m, m.in_b[dl])
                        let hterm = m.bb_last[bb]
                        if step >= 1 && step <= 1000000 && hterm >= 0 && m.in_op[hterm] == MOP_BR_ICMP &&
                           m.in_a[hterm] == v && mir_is_const_i64(m, m.in_b[hterm])
                        {
                            let cc = m.in_sub[hterm]
                            let bound = mir_const_i64_val(m, m.in_b[hterm])
                            let tbb = mir_unpack_true_bb(m.in_imm[hterm])
                            let tr = cfg.bb_to_rpo.get_or(tbb, -1)
                            if (cc == CC_SLT || cc == CC_SLE) &&
                               bound >= 0 && bound <= 1000000000000 &&
                               tr > 0 && mir_dominates(cfg, tr, use_rpo)
                            {
                                return bound
                            }
                        }
                    }
                }
            }
        }
    }
    -1
}

/// Strength-reduces loop-body constant remainders `srem/urem(iv, C)` on proven
/// non-negative, non-overflowing additive induction variables into a branchless
/// cyclic recurrence `m = phi [pre: init % C, latch: select(m+step >= C, m+step-C, m+step)]`.
pub fn opt_mod_iv_sr(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
    let n_rpo = cfg.n_rpo
    if n_rpo <= 2 { return 0 }
    var changes: i64 = 0

    var r: i64 = 1
    while r < n_rpo {
        let hdr = cfg.rpo[r]
        if cfg.is_loop_hdr[r] != 0 && cfg.pred_len[r] == 2 {
            var in_loop = Vec[i64].zeroed(n_rpo)
            var work = Vec[i64].with_capacity(n_rpo)
            in_loop[r] = 1
            let ps = cfg.pred_start[r]
            var latch_r: i64 = -1
            var pre_r: i64 = -1
            var pk: i64 = 0
            while pk < 2 {
                let u = cfg.preds[ps + pk]
                if mir_dominates(cfg, r, u) {
                    latch_r = u
                    if in_loop[u] == 0 {
                        in_loop[u] = 1
                        work.push(u)
                    }
                } else {
                    pre_r = u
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

            if latch_r >= 0 && pre_r >= 0 {
                let pre_bb = cfg.rpo[pre_r]
                let latch_bb = cfg.rpo[latch_r]
                let pre_term = m.bb_last[pre_bb]
                let latch_term = m.bb_last[latch_bb]
                let hterm = m.bb_last[hdr]
                if pre_term >= 0 && m.in_op[pre_term] == MOP_JMP && m.in_imm[pre_term] == hdr &&
                   latch_term >= 0 && m.in_op[latch_term] == MOP_JMP && m.in_imm[latch_term] == hdr &&
                   hterm >= 0 && m.in_op[hterm] == MOP_BR_ICMP && mir_is_const_i64(m, m.in_b[hterm])
                {
                    let hcc = m.in_sub[hterm]
                    let hbound = mir_const_i64_val(m, m.in_b[hterm])
                    let htbb = mir_unpack_true_bb(m.in_imm[hterm])
                    let hfbb = mir_unpack_false_bb(m.in_imm[hterm])
                    let htr = cfg.bb_to_rpo.get_or(htbb, -1)
                    let hfr = cfg.bb_to_rpo.get_or(hfbb, -1)
                    var trip_ub: i64 = -1
                    if (hcc == CC_SLT || hcc == CC_SLE) && hbound >= 0 && hbound <= 1000000000 &&
                       htr >= 0 && in_loop[htr] != 0 && (hfr < 0 || in_loop[hfr] == 0)
                    {
                        let cnt_v = m.in_a[hterm]
                        if cnt_v >= 0 && m.vreg_def[cnt_v] >= 0 && m.in_bb[m.vreg_def[cnt_v]] == hdr &&
                           m.in_op[m.vreg_def[cnt_v]] == MOP_PHI
                        {
                            let cd = m.vreg_def[cnt_v]
                            let cinit = phi_find_val(m, cd, pre_bb)
                            let clatch = phi_find_val(m, cd, latch_bb)
                            if mir_is_const_i64(m, cinit) && clatch >= 0 && m.vreg_def[clatch] >= 0 {
                                let cinit_v = mir_const_i64_val(m, cinit)
                                let cdl = m.vreg_def[clatch]
                                if cinit_v >= 0 && cinit_v <= hbound &&
                                   m.in_dead[cdl] == 0 && m.in_op[cdl] == MOP_ADD &&
                                   m.in_a[cdl] == cnt_v && mir_is_const_i64(m, m.in_b[cdl]) &&
                                   mir_const_i64_val(m, m.in_b[cdl]) == 1
                                {
                                    trip_ub = hbound - cinit_v + 1
                                }
                            }
                        }
                    }

                    if trip_ub > 0 {
                        // Collect candidate additive IV PHIs in `hdr`
                        var piid = m.bb_first[hdr]
                        while piid >= 0 && m.in_op[piid] == MOP_PHI {
                            let pnxt = m.in_next[piid]
                            let pv = m.in_dst[piid]
                            let pinit = phi_find_val(m, piid, pre_bb)
                            let platch = phi_find_val(m, piid, latch_bb)
                            var step: i64 = -1
                            if platch >= 0 && m.vreg_def[platch] >= 0 {
                                let dl = m.vreg_def[platch]
                                if m.in_dead[dl] == 0 && m.in_op[dl] == MOP_ADD {
                                    if m.in_a[dl] == pv && mir_is_const_i64(m, m.in_b[dl]) {
                                        step = mir_const_i64_val(m, m.in_b[dl])
                                    } else if m.in_b[dl] == pv && mir_is_const_i64(m, m.in_a[dl]) {
                                        step = mir_const_i64_val(m, m.in_a[dl])
                                    }
                                }
                            }
                            if step >= 1 && step <= 1000000 {
                                let init_ub = iv_proven_nonneg_ub(m, cfg, pinit, r)
                                if init_ub >= 0 && init_ub + trip_ub * step <= 1000000000000000 {
                                    // Scan loop blocks for `srem/urem(pv, const_C)`
                                    var lr: i64 = 0
                                    while lr < n_rpo {
                                        if in_loop[lr] != 0 {
                                            var iid = m.bb_first[cfg.rpo[lr]]
                                            while iid >= 0 {
                                                let op = m.in_op[iid]
                                                if (op == MOP_SREM || op == MOP_UREM) &&
                                                   m.in_ty[iid] == MT_I64 &&
                                                   m.in_a[iid] == pv && mir_is_const_i64(m, m.in_b[iid])
                                                {
                                                    let cval = mir_const_i64_val(m, m.in_b[iid])
                                                    if cval > 1 && cval <= 2147483647 && !mir_is_pow2_u64(cval) {
                                                        var mod_init: i64 = -1
                                                        if mir_is_const_i64(m, pinit) {
                                                            mod_init = mir_new_vreg(mut m, MT_I64)
                                                            let _ = mir_emit_before(
                                                                mut m, pre_term, MOP_CONST_I64, MT_I64, 0,
                                                                mod_init, -1, -1, -1, mir_const_i64_val(m, pinit) % cval,
                                                            )
                                                        } else {
                                                            let c_pre = mir_new_vreg(mut m, MT_I64)
                                                            let _ = mir_emit_before(mut m, pre_term, MOP_CONST_I64, MT_I64, 0, c_pre, -1, -1, -1, cval)
                                                            mod_init = mir_new_vreg(mut m, MT_I64)
                                                            let _ = mir_emit_before(mut m, pre_term, MOP_SREM, MT_I64, 0, mod_init, pinit, c_pre, -1, 0)
                                                        }
                                                        let s_mod = step % cval
                                                        if s_mod == 0 {
                                                            ic_to_copy(mut m, iid, mod_init)
                                                        } else {
                                                            let thresh = cval - s_mod
                                                            let mod_phi = mir_new_vreg(mut m, MT_I64)
                                                            let c_step = mir_new_vreg(mut m, MT_I64)
                                                            let c_thr = mir_new_vreg(mut m, MT_I64)
                                                            let m_add = mir_new_vreg(mut m, MT_I64)
                                                            let m_sub = mir_new_vreg(mut m, MT_I64)
                                                            let m_ge = mir_new_vreg(mut m, MT_I64)
                                                            let mod_nxt = mir_new_vreg(mut m, MT_I64)
                                                            let _ = mir_emit_before(mut m, latch_term, MOP_CONST_I64, MT_I64, 0, c_step, -1, -1, -1, s_mod)
                                                            let _ = mir_emit_before(mut m, latch_term, MOP_CONST_I64, MT_I64, 0, c_thr, -1, -1, -1, thresh)
                                                            let _ = mir_emit_before(mut m, latch_term, MOP_ADD, MT_I64, 0, m_add, mod_phi, c_step, -1, 0)
                                                            let _ = mir_emit_before(mut m, latch_term, MOP_SUB, MT_I64, 0, m_sub, mod_phi, c_thr, -1, 0)
                                                            let _ = mir_emit_before(mut m, latch_term, MOP_ICMP, MT_I64, CC_SGE, m_ge, mod_phi, c_thr, -1, 0)
                                                            let _ = mir_emit_before(mut m, latch_term, MOP_SELECT, MT_I64, 0, mod_nxt, m_ge, m_sub, m_add, 0)
                                                            var pbbs = Vec[i64].with_capacity(2)
                                                            var pvals = Vec[i64].with_capacity(2)
                                                            pbbs.push(pre_bb); pbbs.push(latch_bb)
                                                            pvals.push(mod_init); pvals.push(mod_nxt)
                                                            let _ = mir_emit_phi(mut m, hdr, MT_I64, mod_phi, pbbs, pvals)
                                                            ic_to_copy(mut m, iid, mod_phi)
                                                        }
                                                        changes += 1
                                                    }
                                                }
                                                iid = m.in_next[iid]
                                            }
                                        }
                                        lr += 1
                                    }
                                }
                            }
                            piid = pnxt
                        }
                    }
                }
            }
        }
        r += 1
    }

    if changes > 0 {
        let _ = opt_copy_prop(mut m, fid)
    }
    changes
}

/// Auto-vectorizes scalar-promoted `Vec.push` loops storing a cyclic modular
/// induction variable (`mod_phi` with step `s_mod` mod `C`) into a 2x `i64x4`
/// (8-element / 64-byte cache-line) SIMD pre-loop whenever `min(n - i, cap - len) >= 8`,
/// falling back seamlessly to the original scalar loop for the 0..7 tail or growth.
pub fn opt_autovec_mod_push(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
    let n_rpo = cfg.n_rpo
    if n_rpo <= 4 { return 0 }
    var vectorized: i64 = 0
    var done_hdrs = HashMap.new()
    let store_sub_i64_8 = mir_pack_store_idx_sub(MW_I64, 8)
    let entry_bb = cfg.rpo[0]

    var r: i64 = 1
    while r < n_rpo {
        let hdr = cfg.rpo[r]
        if cfg.is_loop_hdr[r] != 0 && cfg.pred_len[r] == 2 && !done_hdrs.contains(hdr) {
            let ps = cfg.pred_start[r]
            var pre_r: i64 = -1
            var latch_r: i64 = -1
            var pk: i64 = 0
            while pk < 2 {
                let u = cfg.preds[ps + pk]
                if mir_dominates(cfg, r, u) { latch_r = u } else { pre_r = u }
                pk += 1
            }
            if pre_r >= 0 && latch_r >= 0 {
                let pre_bb = cfg.rpo[pre_r]
                let latch_bb = cfg.rpo[latch_r]
                let pre_term = m.bb_last[pre_bb]
                let latch_term = m.bb_last[latch_bb]
                let hterm = m.bb_last[hdr]
                if pre_term >= 0 && m.in_op[pre_term] == MOP_JMP && m.in_imm[pre_term] == hdr &&
                   latch_term >= 0 && m.in_op[latch_term] == MOP_JMP && m.in_imm[latch_term] == hdr &&
                   hterm >= 0 && m.in_op[hterm] == MOP_BR_ICMP && m.in_sub[hterm] == CC_SLT
                {
                    let body_bb = mir_unpack_true_bb(m.in_imm[hterm])
                    let body_r = cfg.bb_to_rpo.get_or(body_bb, -1)
                    let bterm = if body_bb >= 0 { m.bb_last[body_bb] } else { -1 }
                    // hdr must contain ONLY PHIs + NOPs before hterm
                    var hdr_pure = true
                    var n_phis: i64 = 0
                    var hi = m.bb_first[hdr]
                    while hi >= 0 && hi != hterm {
                        if m.in_op[hi] == MOP_PHI { n_phis += 1 }
                        else if m.in_op[hi] != MOP_NOP { hdr_pure = false; break }
                        hi = m.in_next[hi]
                    }
                    // body_bb must have ONLY `br_icmp ne/slt/ult len, cap, fast_bb, grow_bb`
                    var body_pure = hdr_pure && n_phis == 5 && body_r > 0 && cfg.pred_len[body_r] == 1 &&
                        bterm >= 0 && m.in_op[bterm] == MOP_BR_ICMP &&
                        (m.in_sub[bterm] == CC_NE || m.in_sub[bterm] == CC_SLT || m.in_sub[bterm] == CC_ULT)
                    if body_pure {
                        var bi = m.bb_first[body_bb]
                        while bi >= 0 && bi != bterm {
                            if m.in_op[bi] != MOP_NOP && m.in_op[bi] != MOP_CONST_I64 { body_pure = false; break }
                            bi = m.in_next[bi]
                        }
                    }
                    if body_pure {
                        let fast_bb = mir_unpack_true_bb(m.in_imm[bterm])
                        let fterm = m.bb_last[fast_bb]
                        let len_phi_v = m.in_a[bterm]
                        let cap_phi_v = m.in_b[bterm]
                        let iv_i_v = m.in_a[hterm]
                        let n_v = m.in_b[hterm]
                        // fast_bb must contain ONLY `store_idx.i64 [data+len*8], mod_phi`, `len_inc = add len, 1`, `jmp latch_bb`
                        var store_iid: i64 = -1
                        var len_inc_iid: i64 = -1
                        var fast_ok = fterm >= 0 && m.in_op[fterm] == MOP_JMP && m.in_imm[fterm] == latch_bb
                        if fast_ok {
                            var fi = m.bb_first[fast_bb]
                            while fi >= 0 && fi != fterm {
                                let fop = m.in_op[fi]
                                if fop == MOP_STORE_IDX && store_iid < 0 &&
                                   m.in_sub[fi] == store_sub_i64_8 && m.in_imm[fi] == 0 &&
                                   m.in_b[fi] == len_phi_v
                                {
                                    store_iid = fi
                                } else if fop == MOP_ADD && len_inc_iid < 0 &&
                                          m.in_a[fi] == len_phi_v && mir_is_const_i64(m, m.in_b[fi]) &&
                                          mir_const_i64_val(m, m.in_b[fi]) == 1
                                {
                                    len_inc_iid = fi
                                } else if fop != MOP_NOP && fop != MOP_CONST_I64 {
                                    fast_ok = false
                                    break
                                }
                                fi = m.in_next[fi]
                            }
                        }
                        if fast_ok && store_iid >= 0 && len_inc_iid >= 0 {
                            let data_phi_v = m.in_a[store_iid]
                            let mod_phi_v = m.in_c[store_iid]
                            let len_inc_v = m.in_dst[len_inc_iid]
                            // Verify all 5 hdr PHIs match {iv_i, data, len, cap, mod}
                            var p_i: i64 = -1
                            var p_data: i64 = -1
                            var p_len: i64 = -1
                            var p_cap: i64 = -1
                            var p_mod: i64 = -1
                            hi = m.bb_first[hdr]
                            while hi >= 0 && m.in_op[hi] == MOP_PHI {
                                let dv = m.in_dst[hi]
                                if dv == iv_i_v { p_i = hi }
                                else if dv == data_phi_v { p_data = hi }
                                else if dv == len_phi_v { p_len = hi }
                                else if dv == cap_phi_v { p_cap = hi }
                                else if dv == mod_phi_v { p_mod = hi }
                                hi = m.in_next[hi]
                            }
                            if p_i >= 0 && p_data >= 0 && p_len >= 0 && p_cap >= 0 && p_mod >= 0 {
                                // Verify latch_bb merges (data, len_inc, cap) from fast_bb, increments iv_i by 1,
                                // and updates mod_phi via `select(icmp sge mod, thr, sub(mod, thr), add(mod, step))`.
                                let l_i = phi_find_val(m, p_i, latch_bb)
                                let l_data = phi_find_val(m, p_data, latch_bb)
                                let l_len = phi_find_val(m, p_len, latch_bb)
                                let l_cap = phi_find_val(m, p_cap, latch_bb)
                                let l_mod = phi_find_val(m, p_mod, latch_bb)
                                var step_v: i64 = -1
                                var thr_v: i64 = -1
                                var latch_ok = false
                                if l_i >= 0 && l_data >= 0 && l_len >= 0 && l_cap >= 0 && l_mod >= 0 &&
                                   m.vreg_def[l_i] >= 0 && m.vreg_def[l_data] >= 0 && m.vreg_def[l_len] >= 0 &&
                                   m.vreg_def[l_cap] >= 0 && m.vreg_def[l_mod] >= 0
                                {
                                    let di_i = m.vreg_def[l_i]
                                    let di_data = m.vreg_def[l_data]
                                    let di_len = m.vreg_def[l_len]
                                    let di_cap = m.vreg_def[l_cap]
                                    let di_mod = m.vreg_def[l_mod]
                                    if m.in_bb[di_i] == latch_bb && m.in_op[di_i] == MOP_ADD &&
                                       m.in_a[di_i] == iv_i_v && mir_is_const_i64(m, m.in_b[di_i]) &&
                                       mir_const_i64_val(m, m.in_b[di_i]) == 1 &&
                                       m.in_bb[di_data] == latch_bb && m.in_op[di_data] == MOP_PHI &&
                                       phi_find_val(m, di_data, fast_bb) == data_phi_v &&
                                       m.in_bb[di_len] == latch_bb && m.in_op[di_len] == MOP_PHI &&
                                       phi_find_val(m, di_len, fast_bb) == len_inc_v &&
                                       m.in_bb[di_cap] == latch_bb && m.in_op[di_cap] == MOP_PHI &&
                                       phi_find_val(m, di_cap, fast_bb) == cap_phi_v &&
                                       m.in_bb[di_mod] == latch_bb && m.in_op[di_mod] == MOP_SELECT
                                    {
                                        let sel_c = m.in_a[di_mod]
                                        let sel_t = m.in_b[di_mod]
                                        let sel_f = m.in_c[di_mod]
                                        if sel_c >= 0 && sel_t >= 0 && sel_f >= 0 &&
                                           m.vreg_def[sel_c] >= 0 && m.vreg_def[sel_t] >= 0 && m.vreg_def[sel_f] >= 0
                                        {
                                            let dc = m.vreg_def[sel_c]
                                            let dt = m.vreg_def[sel_t]
                                            let df = m.vreg_def[sel_f]
                                            if m.in_op[dc] == MOP_ICMP && m.in_sub[dc] == CC_SGE &&
                                               m.in_a[dc] == mod_phi_v && mir_is_const_i64(m, m.in_b[dc]) &&
                                               m.in_op[dt] == MOP_SUB && m.in_a[dt] == mod_phi_v &&
                                               mir_is_const_i64(m, m.in_b[dt]) &&
                                               m.in_op[df] == MOP_ADD && m.in_a[df] == mod_phi_v &&
                                               mir_is_const_i64(m, m.in_b[df])
                                            {
                                                let thr0 = mir_const_i64_val(m, m.in_b[dc])
                                                let thr1 = mir_const_i64_val(m, m.in_b[dt])
                                                let stp0 = mir_const_i64_val(m, m.in_b[df])
                                                if thr0 == thr1 && thr0 > 0 && stp0 > 0 && thr0 + stp0 <= 2147483647 {
                                                    step_v = stp0
                                                    thr_v = thr0
                                                    latch_ok = true
                                                }
                                            }
                                        }
                                    }
                                }
                                // Also ensure latch_bb has no unexpected side-effect instructions
                                if latch_ok {
                                    var li = m.bb_first[latch_bb]
                                    while li >= 0 && li != latch_term {
                                        let lop = m.in_op[li]
                                        if lop != MOP_PHI && lop != MOP_ADD && lop != MOP_SUB &&
                                           lop != MOP_ICMP && lop != MOP_SELECT && lop != MOP_CONST_I64 && lop != MOP_NOP
                                        {
                                            latch_ok = false
                                            break
                                        }
                                        li = m.in_next[li]
                                    }
                                }
                                let empty_map = HashMap.new()
                                if latch_ok && licm_vreg_is_inv(m, cfg, r, empty_map, n_v) {
                                    let i_init = phi_find_val(m, p_i, pre_bb)
                                    let data_init = phi_find_val(m, p_data, pre_bb)
                                    let len_init = phi_find_val(m, p_len, pre_bb)
                                    let cap_init = phi_find_val(m, p_cap, pre_bb)
                                    let mod_init = phi_find_val(m, p_mod, pre_bb)
                                    let cval = step_v + thr_v
                                    let s8 = (step_v * 8) % cval

                                    let v_g0 = mir_add_bb(mut m, fid)
                                    let v_g1 = mir_add_bb(mut m, fid)
                                    let v_g2 = mir_add_bb(mut m, fid)
                                    let v_g3 = mir_add_bb(mut m, fid)
                                    let v_prep = mir_add_bb(mut m, fid)
                                    let v_hdr = mir_add_bb(mut m, fid)
                                    let v_body = mir_add_bb(mut m, fid)
                                    let v_exit = mir_add_bb(mut m, fid)
                                    done_hdrs.insert(hdr, 1)
                                    done_hdrs.insert(v_hdr, 1)

                                    let _ = mir_redirect_term(mut m, pre_bb, hdr, v_g0)

                                    // Safe overflow-free guard chain:
                                    // len_init >= 0 && i_init >= 0 && cap_init > len_init && n_v > i_init && min(rem_i, rem_cap) >= 8
                                    let c0 = mir_new_vreg(mut m, MT_I64)
                                    let _ = mir_emit(mut m, v_g0, MOP_CONST_I64, MT_I64, 0, c0, -1, -1, -1, 0)
                                    let _ = mir_emit(mut m, v_g0, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, len_init, c0, -1, mir_pack_bb_pair(v_g1, hdr))
                                    let _ = mir_emit(mut m, v_g1, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, i_init, c0, -1, mir_pack_bb_pair(v_g2, hdr))
                                    let _ = mir_emit(mut m, v_g2, MOP_BR_ICMP, MT_VOID, CC_SGT, -1, cap_init, len_init, -1, mir_pack_bb_pair(v_g3, hdr))
                                    let rem_cap = mir_new_vreg(mut m, MT_I64)
                                    let _ = mir_emit(mut m, v_g3, MOP_SUB, MT_I64, 0, rem_cap, cap_init, len_init, -1, 0)
                                    let c8 = mir_new_vreg(mut m, MT_I64)
                                    let _ = mir_emit(mut m, v_g3, MOP_CONST_I64, MT_I64, 0, c8, -1, -1, -1, 8)
                                    let v_g4 = mir_add_bb(mut m, fid)
                                    let _ = mir_emit(mut m, v_g3, MOP_BR_ICMP, MT_VOID, CC_SGT, -1, n_v, i_init, -1, mir_pack_bb_pair(v_g4, hdr))
                                    let rem_i = mir_new_vreg(mut m, MT_I64)
                                    let _ = mir_emit(mut m, v_g4, MOP_SUB, MT_I64, 0, rem_i, n_v, i_init, -1, 0)
                                    let cmp_rc = mir_new_vreg(mut m, MT_I64)
                                    let _ = mir_emit(mut m, v_g4, MOP_ICMP, MT_I64, CC_SLT, cmp_rc, rem_i, rem_cap, -1, 0)
                                    let avail = mir_new_vreg(mut m, MT_I64)
                                    let _ = mir_emit(mut m, v_g4, MOP_SELECT, MT_I64, 0, avail, cmp_rc, rem_i, rem_cap, 0)
                                    let _ = mir_emit(mut m, v_g4, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, avail, c8, -1, mir_pack_bb_pair(v_prep, hdr))

                                    // Reserve 64-byte aligned stack slot in function entry block for packing v0/v1
                                    let slot = mir_new_vreg(mut m, MT_PTR)
                                    let _ = mir_emit_before(mut m, m.bb_last[entry_bb], MOP_ALLOCA, MT_PTR, 16, slot, -1, -1, -1, 64)

                                    // v_prep: compute v_end = i_init + (avail & ~7) and pack [m0..m7] into v0/v1
                                    let cm8 = mir_new_vreg(mut m, MT_I64)
                                    let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, cm8, -1, -1, -1, -8)
                                    let avail8 = mir_new_vreg(mut m, MT_I64)
                                    let _ = mir_emit(mut m, v_prep, MOP_AND, MT_I64, 0, avail8, avail, cm8, -1, 0)
                                    let v_end = mir_new_vreg(mut m, MT_I64)
                                    let _ = mir_emit(mut m, v_prep, MOP_ADD, MT_I64, 0, v_end, i_init, avail8, -1, 0)

                                    let cs1 = mir_new_vreg(mut m, MT_I64)
                                    let ct1 = mir_new_vreg(mut m, MT_I64)
                                    let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, cs1, -1, -1, -1, step_v)
                                    let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, ct1, -1, -1, -1, thr_v)
                                    var cur_m = mod_init
                                    let _ = mir_emit(mut m, v_prep, MOP_STORE, MT_VOID, MW_I64, -1, slot, cur_m, -1, 0)
                                    var lane: i64 = 1
                                    while lane < 8 {
                                        let ma = mir_new_vreg(mut m, MT_I64)
                                        let ms = mir_new_vreg(mut m, MT_I64)
                                        let mg = mir_new_vreg(mut m, MT_I64)
                                        let mn = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, v_prep, MOP_ADD, MT_I64, 0, ma, cur_m, cs1, -1, 0)
                                        let _ = mir_emit(mut m, v_prep, MOP_SUB, MT_I64, 0, ms, cur_m, ct1, -1, 0)
                                        let _ = mir_emit(mut m, v_prep, MOP_ICMP, MT_I64, CC_SGE, mg, cur_m, ct1, -1, 0)
                                        let _ = mir_emit(mut m, v_prep, MOP_SELECT, MT_I64, 0, mn, mg, ms, ma, 0)
                                        let _ = mir_emit(mut m, v_prep, MOP_STORE, MT_VOID, MW_I64, -1, slot, mn, -1, lane * 8)
                                        cur_m = mn
                                        lane += 1
                                    }
                                    let v0_init = mir_new_vreg(mut m, MT_V256)
                                    let v1_init = mir_new_vreg(mut m, MT_V256)
                                    let _ = mir_emit(mut m, v_prep, MOP_VLOAD, MT_V256, VSUB_I64X4, v0_init, slot, -1, -1, 0)
                                    let _ = mir_emit(mut m, v_prep, MOP_VLOAD, MT_V256, VSUB_I64X4, v1_init, slot, -1, -1, 32)

                                    var vs8_vec: i64 = -1
                                    var vt8_vec: i64 = -1
                                    var vt8m1_vec: i64 = -1
                                    if s8 > 0 {
                                        let thr8 = cval - s8
                                        let cs8 = mir_new_vreg(mut m, MT_I64)
                                        let ct8 = mir_new_vreg(mut m, MT_I64)
                                        let ct8m1 = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, cs8, -1, -1, -1, s8)
                                        let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, ct8, -1, -1, -1, thr8)
                                        let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, ct8m1, -1, -1, -1, thr8 - 1)
                                        vs8_vec = mir_new_vreg(mut m, MT_V256)
                                        vt8_vec = mir_new_vreg(mut m, MT_V256)
                                        vt8m1_vec = mir_new_vreg(mut m, MT_V256)
                                        let _ = mir_emit(mut m, v_prep, MOP_VSPLAT, MT_V256, VSUB_I64X4, vs8_vec, cs8, -1, -1, 0)
                                        let _ = mir_emit(mut m, v_prep, MOP_VSPLAT, MT_V256, VSUB_I64X4, vt8_vec, ct8, -1, -1, 0)
                                        let _ = mir_emit(mut m, v_prep, MOP_VSPLAT, MT_V256, VSUB_I64X4, vt8m1_vec, ct8m1, -1, -1, 0)
                                    }
                                    let _ = mir_emit(mut m, v_prep, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, v_hdr)

                                    // v_hdr: PHIs (vi, vl, vv0, vv1) + `br_icmp slt vi, v_end, v_body, v_exit`
                                    let vi = mir_new_vreg(mut m, MT_I64)
                                    let vl = mir_new_vreg(mut m, MT_I64)
                                    let vv0 = mir_new_vreg(mut m, MT_V256)
                                    let vv1 = mir_new_vreg(mut m, MT_V256)
                                    let vi_nxt = mir_new_vreg(mut m, MT_I64)
                                    let vl_nxt = mir_new_vreg(mut m, MT_I64)
                                    var vv0_nxt = vv0
                                    var vv1_nxt = vv1
                                    if s8 > 0 {
                                        vv0_nxt = mir_new_vreg(mut m, MT_V256)
                                        vv1_nxt = mir_new_vreg(mut m, MT_V256)
                                    }
                                    var bbs_v = Vec[i64].with_capacity(2)
                                    bbs_v.push(v_prep); bbs_v.push(v_body)
                                    var vals_i = Vec[i64].with_capacity(2)
                                    vals_i.push(i_init); vals_i.push(vi_nxt)
                                    var vals_l = Vec[i64].with_capacity(2)
                                    vals_l.push(len_init); vals_l.push(vl_nxt)
                                    var vals_0 = Vec[i64].with_capacity(2)
                                    vals_0.push(v0_init); vals_0.push(vv0_nxt)
                                    var vals_1 = Vec[i64].with_capacity(2)
                                    vals_1.push(v1_init); vals_1.push(vv1_nxt)
                                    let _ = mir_emit_phi(mut m, v_hdr, MT_I64, vi, bbs_v, vals_i)
                                    let _ = mir_emit_phi(mut m, v_hdr, MT_I64, vl, bbs_v, vals_l)
                                    let _ = mir_emit_phi(mut m, v_hdr, MT_V256, vv0, bbs_v, vals_0)
                                    let _ = mir_emit_phi(mut m, v_hdr, MT_V256, vv1, bbs_v, vals_1)
                                    let _ = mir_emit(mut m, v_hdr, MOP_BR_ICMP, MT_VOID, CC_SLT, -1, vi, v_end, -1, mir_pack_bb_pair(v_body, v_exit))

                                    // v_body: store 2x i64x4 (64B) + branchless vector mod update + step by 8
                                    let ptr = mir_new_vreg(mut m, MT_PTR)
                                    let _ = mir_emit(mut m, v_body, MOP_LEA, MT_PTR, 0, ptr, data_init, vl, 8, 0)
                                    let _ = mir_emit(mut m, v_body, MOP_VSTORE, MT_VOID, VSUB_I64X4, -1, ptr, vv0, -1, 0)
                                    let _ = mir_emit(mut m, v_body, MOP_VSTORE, MT_VOID, VSUB_I64X4, -1, ptr, vv1, -1, 32)
                                    if s8 > 0 {
                                        let a0 = mir_new_vreg(mut m, MT_V256)
                                        let s0 = mir_new_vreg(mut m, MT_V256)
                                        let m0 = mir_new_vreg(mut m, MT_V256)
                                        let _ = mir_emit(mut m, v_body, MOP_VADD, MT_V256, VSUB_I64X4, a0, vv0, vs8_vec, -1, 0)
                                        let _ = mir_emit(mut m, v_body, MOP_VSUB, MT_V256, VSUB_I64X4, s0, vv0, vt8_vec, -1, 0)
                                        let _ = mir_emit(mut m, v_body, MOP_VCMP, MT_V256, VSUB_I64X4, m0, vv0, vt8m1_vec, -1, CC_SGT)
                                        let _ = mir_emit(mut m, v_body, MOP_VBLEND, MT_V256, VSUB_I64X4, vv0_nxt, m0, s0, a0, 0)
                                        let a1 = mir_new_vreg(mut m, MT_V256)
                                        let s1 = mir_new_vreg(mut m, MT_V256)
                                        let m1 = mir_new_vreg(mut m, MT_V256)
                                        let _ = mir_emit(mut m, v_body, MOP_VADD, MT_V256, VSUB_I64X4, a1, vv1, vs8_vec, -1, 0)
                                        let _ = mir_emit(mut m, v_body, MOP_VSUB, MT_V256, VSUB_I64X4, s1, vv1, vt8_vec, -1, 0)
                                        let _ = mir_emit(mut m, v_body, MOP_VCMP, MT_V256, VSUB_I64X4, m1, vv1, vt8m1_vec, -1, CC_SGT)
                                        let _ = mir_emit(mut m, v_body, MOP_VBLEND, MT_V256, VSUB_I64X4, vv1_nxt, m1, s1, a1, 0)
                                    }
                                    let _ = mir_emit(mut m, v_body, MOP_ADD, MT_I64, 0, vi_nxt, vi, c8, -1, 0)
                                    let _ = mir_emit(mut m, v_body, MOP_ADD, MT_I64, 0, vl_nxt, vl, c8, -1, 0)
                                    let _ = mir_emit(mut m, v_body, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, v_hdr)

                                    // v_exit: extract lane 0 of vv0 as next scalar mod value, jump to scalar tail hdr
                                    let mod_after = mir_new_vreg(mut m, MT_I64)
                                    let _ = mir_emit(mut m, v_exit, MOP_VEXTRACT, MT_I64, VSUB_I64X4, mod_after, vv0, -1, -1, 0)
                                    let _ = mir_emit(mut m, v_exit, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, hdr)

                                    // Rewire all 5 hdr PHIs from `pre_bb` to `{v_g0..v_g4, v_exit}`
                                    let _ = phi_remove_pred_inst(mut m, p_i, pre_bb)
                                    phi_add_entry_inst(mut m, p_i, v_g0, i_init)
                                    phi_add_entry_inst(mut m, p_i, v_g1, i_init)
                                    phi_add_entry_inst(mut m, p_i, v_g2, i_init)
                                    phi_add_entry_inst(mut m, p_i, v_g3, i_init)
                                    phi_add_entry_inst(mut m, p_i, v_g4, i_init)
                                    phi_add_entry_inst(mut m, p_i, v_exit, vi)

                                    let _ = phi_remove_pred_inst(mut m, p_data, pre_bb)
                                    phi_add_entry_inst(mut m, p_data, v_g0, data_init)
                                    phi_add_entry_inst(mut m, p_data, v_g1, data_init)
                                    phi_add_entry_inst(mut m, p_data, v_g2, data_init)
                                    phi_add_entry_inst(mut m, p_data, v_g3, data_init)
                                    phi_add_entry_inst(mut m, p_data, v_g4, data_init)
                                    phi_add_entry_inst(mut m, p_data, v_exit, data_init)

                                    let _ = phi_remove_pred_inst(mut m, p_len, pre_bb)
                                    phi_add_entry_inst(mut m, p_len, v_g0, len_init)
                                    phi_add_entry_inst(mut m, p_len, v_g1, len_init)
                                    phi_add_entry_inst(mut m, p_len, v_g2, len_init)
                                    phi_add_entry_inst(mut m, p_len, v_g3, len_init)
                                    phi_add_entry_inst(mut m, p_len, v_g4, len_init)
                                    phi_add_entry_inst(mut m, p_len, v_exit, vl)

                                    let _ = phi_remove_pred_inst(mut m, p_cap, pre_bb)
                                    phi_add_entry_inst(mut m, p_cap, v_g0, cap_init)
                                    phi_add_entry_inst(mut m, p_cap, v_g1, cap_init)
                                    phi_add_entry_inst(mut m, p_cap, v_g2, cap_init)
                                    phi_add_entry_inst(mut m, p_cap, v_g3, cap_init)
                                    phi_add_entry_inst(mut m, p_cap, v_g4, cap_init)
                                    phi_add_entry_inst(mut m, p_cap, v_exit, cap_init)

                                    let _ = phi_remove_pred_inst(mut m, p_mod, pre_bb)
                                    phi_add_entry_inst(mut m, p_mod, v_g0, mod_init)
                                    phi_add_entry_inst(mut m, p_mod, v_g1, mod_init)
                                    phi_add_entry_inst(mut m, p_mod, v_g2, mod_init)
                                    phi_add_entry_inst(mut m, p_mod, v_g3, mod_init)
                                    phi_add_entry_inst(mut m, p_mod, v_g4, mod_init)
                                    phi_add_entry_inst(mut m, p_mod, v_exit, mod_after)

                                    vectorized += 1
                                }
                            }
                        }
                    }
                }
            }
        }
        r += 1
    }
    vectorized
}

fn mir_bb_is_trap(m: MirMod, bb: i64) -> bool {
    if bb < 0 || bb >= m.bb_last.len() || m.bb_dead[bb] != 0 { return false }
    let term = m.bb_last[bb]
    term >= 0 && (m.in_op[term] == MOP_UNREACHABLE || m.in_op[term] == MOP_TRAP)
}

fn axpy_emit_vec_chunk(
    mut m: MirMod,
    bb: i64,
    pc: i64,
    pb: i64,
    valpha: i64,
    disp: i64,
) {
    let vc = mir_new_vreg(mut m, MT_V256)
    let vb = mir_new_vreg(mut m, MT_V256)
    let vr = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit(mut m, bb, MOP_VLOAD, MT_V256, VSUB_F64X4, vc, pc, -1, -1, disp)
    let _ = mir_emit(mut m, bb, MOP_VLOAD, MT_V256, VSUB_F64X4, vb, pb, -1, -1, disp)
    let _ = mir_emit(mut m, bb, MOP_VFMA, MT_V256, VSUB_F64X4, vr, valpha, vb, vc, 0)
    let _ = mir_emit(mut m, bb, MOP_VSTORE, MT_VOID, VSUB_F64X4, -1, pc, vr, -1, disp)
}

/// Auto-vectorizes counted `f64` AXPY loops:
///   `for j in start..limit { c[c_off + j] = c[c_off + j] (+|-) alpha * b[b_off + j] }`
/// (including loops with inline unsigned bounds checks and `--checked-arith`
/// overflow checks) into a 16-wide (`4 x f64x4`) + 4-wide (`f64x4`) SIMD fast
/// path guarded by overflow-free bounds and exact pointer non-aliasing checks,
/// falling back to the original scalar loop for remainder or failed guards.
pub fn opt_autovec_axpy(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
    let n_rpo = cfg.n_rpo
    if n_rpo <= 2 { return 0 }

    let store_sub_f64_8 = mir_pack_store_idx_sub(MW_F64, 8)
    let empty_map = HashMap.new()
    var vectorized: i64 = 0
    var done_hdrs = HashMap.with_capacity(8)

    var r: i64 = 1
    while r < n_rpo {
        let hdr = cfg.rpo[r]
        if cfg.is_loop_hdr[r] != 0 && cfg.pred_len[r] == 2 && !done_hdrs.contains(hdr) {
            let ps = cfg.pred_start[r]
            var pre_r: i64 = -1
            var latch_r: i64 = -1
            var pk: i64 = 0
            while pk < 2 {
                let u = cfg.preds[ps + pk]
                if mir_dominates(cfg, r, u) { latch_r = u } else { pre_r = u }
                pk += 1
            }
            let hterm = m.bb_last[hdr]
            if pre_r >= 0 && latch_r >= 0 && hterm >= 0 &&
               m.in_op[hterm] == MOP_BR_ICMP && m.in_sub[hterm] == CC_SLT
            {
                let pre_bb = cfg.rpo[pre_r]
                let latch_bb = cfg.rpo[latch_r]
                // Header must have exactly 1 MT_I64 PHI (iv) before hterm
                var iv_phi: i64 = -1
                var hdr_ok = true
                var hi = m.bb_first[hdr]
                while hi >= 0 && hi != hterm {
                    let hop = m.in_op[hi]
                    if hop == MOP_PHI {
                        if iv_phi >= 0 || m.in_ty[hi] != MT_I64 || m.in_aux_len[hi] != 2 {
                            hdr_ok = false
                            break
                        }
                        iv_phi = hi
                    } else if hop != MOP_NOP && hop != MOP_CONST_I64 {
                        hdr_ok = false
                        break
                    }
                    hi = m.in_next[hi]
                }
                let iv_v = if iv_phi >= 0 { m.in_dst[iv_phi] } else { -1 }
                let limit_v = m.in_b[hterm]
                if hdr_ok && iv_phi >= 0 && m.in_a[hterm] == iv_v &&
                   licm_vreg_is_inv(m, cfg, r, empty_map, limit_v)
                {
                    let body0 = mir_unpack_true_bb(m.in_imm[hterm])
                    let exit_bb = mir_unpack_false_bb(m.in_imm[hterm])
                    if body0 != hdr && exit_bb != hdr && body0 != exit_bb {
                        // Walk the linear chain of single-pred body blocks to latch_bb
                        var body_bbs = Vec[i64].with_capacity(8)
                        var body_set = HashMap.with_capacity(8)
                        var bchk_idx = Vec[i64].with_capacity(4)
                        var bchk_len = Vec[i64].with_capacity(4)
                        var ovf_iids = HashMap.with_capacity(4)
                        var ovf_a = Vec[i64].with_capacity(4)
                        var ovf_b = Vec[i64].with_capacity(4)
                        var chain_ok = true
                        var cur = body0
                        var steps: i64 = 0
                        while steps < 10 {
                            steps += 1
                            let cr = cfg.bb_to_rpo.get_or(cur, -1)
                            if cr <= 0 || cfg.pred_len[cr] != 1 || body_set.contains(cur) {
                                chain_ok = false
                                break
                            }
                            if m.bb_first[cur] >= 0 && m.in_op[m.bb_first[cur]] == MOP_PHI {
                                chain_ok = false
                                break
                            }
                            body_bbs.push(cur)
                            body_set.insert(cur, 1)
                            let ct = m.bb_last[cur]
                            if ct < 0 { chain_ok = false; break }
                            let ctop = m.in_op[ct]
                            if ctop == MOP_JMP {
                                if m.in_imm[ct] != hdr || cur != latch_bb {
                                    chain_ok = false
                                }
                                break
                            } else if ctop == MOP_BR_ICMP && m.in_sub[ct] == CC_ULT {
                                let tb = mir_unpack_true_bb(m.in_imm[ct])
                                let fb = mir_unpack_false_bb(m.in_imm[ct])
                                if mir_bb_is_trap(m, fb) {
                                    bchk_idx.push(m.in_a[ct])
                                    bchk_len.push(m.in_b[ct])
                                    cur = tb
                                } else {
                                    chain_ok = false
                                    break
                                }
                            } else if ctop == MOP_BR {
                                let tb = m.in_b[ct]
                                let fb = m.in_c[ct]
                                let cv = m.in_a[ct]
                                if mir_bb_is_trap(m, tb) && cv >= 0 && m.vreg_def[cv] >= 0 {
                                    let dcv = m.vreg_def[cv]
                                    if m.in_dead[dcv] == 0 && m.in_op[dcv] == MOP_SADD_OVF &&
                                       m.in_bb[dcv] == cur
                                    {
                                        ovf_iids.insert(dcv, 1)
                                        ovf_a.push(m.in_a[dcv])
                                        ovf_b.push(m.in_b[dcv])
                                        cur = fb
                                    } else {
                                        chain_ok = false
                                        break
                                    }
                                } else {
                                    chain_ok = false
                                    break
                                }
                            } else {
                                chain_ok = false
                                break
                            }
                        }
                        if steps >= 10 { chain_ok = false }

                        if chain_ok && body_bbs.len() > 0 && body_bbs[body_bbs.len() - 1] == latch_bb {
                            let iv_next_v = phi_find_val(m, iv_phi, latch_bb)
                            var ld_iids = Vec[i64].with_capacity(2)
                            var add_iids = Vec[i64].with_capacity(4)
                            var fmul_iid: i64 = -1
                            var fadd_iid: i64 = -1
                            var store_iid: i64 = -1
                            var iv_inc_iid: i64 = -1
                            var body_defs = HashMap.with_capacity(16)
                            var body_ok = true

                            var bi: i64 = 0
                            while bi < body_bbs.len() && body_ok {
                                let b = body_bbs[bi]
                                let bterm = m.bb_last[b]
                                var iid = m.bb_first[b]
                                while iid >= 0 && iid != bterm {
                                    let op = m.in_op[iid]
                                    let dst = m.in_dst[iid]
                                    if dst >= 0 { body_defs.insert(dst, 1) }
                                    if op == MOP_NOP || op == MOP_CONST_I64 || ovf_iids.contains(iid) {
                                        // allowed
                                    } else if op == MOP_LOAD_IDX && m.in_sub[iid] == MW_F64 &&
                                              m.in_c[iid] == 8 && m.in_imm[iid] == 0
                                    {
                                        ld_iids.push(iid)
                                        if ld_iids.len() > 2 { body_ok = false; break }
                                    } else if op == MOP_STORE_IDX && m.in_sub[iid] == store_sub_f64_8 &&
                                              m.in_imm[iid] == 0 && store_iid < 0
                                    {
                                        store_iid = iid
                                    } else if op == MOP_FMUL && m.in_ty[iid] == MT_F64 && fmul_iid < 0 {
                                        fmul_iid = iid
                                    } else if (op == MOP_FADD || op == MOP_FSUB) &&
                                              m.in_ty[iid] == MT_F64 && fadd_iid < 0
                                    {
                                        fadd_iid = iid
                                    } else if op == MOP_ADD && m.in_ty[iid] == MT_I64 {
                                        if dst == iv_next_v {
                                            if iv_inc_iid >= 0 { body_ok = false; break }
                                            iv_inc_iid = iid
                                        } else {
                                            add_iids.push(iid)
                                            if add_iids.len() > 2 { body_ok = false; break }
                                        }
                                    } else {
                                        body_ok = false
                                        break
                                    }
                                    iid = m.in_next[iid]
                                }
                                bi += 1
                            }

                            if body_ok && ld_iids.len() == 2 && store_iid >= 0 &&
                               fmul_iid >= 0 && fadd_iid >= 0 && iv_inc_iid >= 0
                            {
                                // Verify iv_next = iv + 1
                                let inc_ok =
                                    (m.in_a[iv_inc_iid] == iv_v && mir_is_const_i64(m, m.in_b[iv_inc_iid]) &&
                                     mir_const_i64_val(m, m.in_b[iv_inc_iid]) == 1) ||
                                    (m.in_b[iv_inc_iid] == iv_v && mir_is_const_i64(m, m.in_a[iv_inc_iid]) &&
                                     mir_const_i64_val(m, m.in_a[iv_inc_iid]) == 1)

                                let c_ptr = m.in_a[store_iid]
                                let idx_c = m.in_b[store_iid]
                                let store_val = m.in_c[store_iid]
                                let fadd_dst = m.in_dst[fadd_iid]
                                let fmul_dst = m.in_dst[fmul_iid]
                                let is_sub = m.in_op[fadd_iid] == MOP_FSUB

                                // Match ld_c (same base & idx as store) and ld_b (the other load)
                                var ld_c_iid: i64 = -1
                                var ld_b_iid: i64 = -1
                                if m.in_a[ld_iids[0]] == c_ptr && m.in_b[ld_iids[0]] == idx_c {
                                    ld_c_iid = ld_iids[0]
                                    ld_b_iid = ld_iids[1]
                                } else if m.in_a[ld_iids[1]] == c_ptr && m.in_b[ld_iids[1]] == idx_c {
                                    ld_c_iid = ld_iids[1]
                                    ld_b_iid = ld_iids[0]
                                }

                                if inc_ok && ld_c_iid >= 0 && ld_b_iid >= 0 && store_val == fadd_dst {
                                    let ld_c_v = m.in_dst[ld_c_iid]
                                    let ld_b_v = m.in_dst[ld_b_iid]
                                    let b_ptr = m.in_a[ld_b_iid]
                                    let idx_b = m.in_b[ld_b_iid]

                                    let acc_ok = if is_sub {
                                        m.in_a[fadd_iid] == ld_c_v && m.in_b[fadd_iid] == fmul_dst
                                    } else {
                                        (m.in_a[fadd_iid] == ld_c_v && m.in_b[fadd_iid] == fmul_dst) ||
                                        (m.in_b[fadd_iid] == ld_c_v && m.in_a[fadd_iid] == fmul_dst)
                                    }

                                    var alpha_v: i64 = -1
                                    if m.in_a[fmul_iid] == ld_b_v {
                                        alpha_v = m.in_b[fmul_iid]
                                    } else if m.in_b[fmul_iid] == ld_b_v {
                                        alpha_v = m.in_a[fmul_iid]
                                    }

                                    // Extract optional loop-invariant row offsets c_off, b_off
                                    var c_off: i64 = -1
                                    var idx_c_ok = false
                                    if idx_c == iv_v {
                                        idx_c_ok = true
                                    } else if idx_c >= 0 && m.vreg_def[idx_c] >= 0 {
                                        let di = m.vreg_def[idx_c]
                                        if body_set.contains(m.in_bb[di]) && m.in_op[di] == MOP_ADD {
                                            if m.in_a[di] == iv_v && licm_vreg_is_inv(m, cfg, r, empty_map, m.in_b[di]) {
                                                c_off = m.in_b[di]
                                                idx_c_ok = true
                                            } else if m.in_b[di] == iv_v && licm_vreg_is_inv(m, cfg, r, empty_map, m.in_a[di]) {
                                                c_off = m.in_a[di]
                                                idx_c_ok = true
                                            }
                                        }
                                    }

                                    var b_off: i64 = -1
                                    var idx_b_ok = false
                                    if idx_b == iv_v {
                                        idx_b_ok = true
                                    } else if idx_b >= 0 && m.vreg_def[idx_b] >= 0 {
                                        let di = m.vreg_def[idx_b]
                                        if body_set.contains(m.in_bb[di]) && m.in_op[di] == MOP_ADD {
                                            if m.in_a[di] == iv_v && licm_vreg_is_inv(m, cfg, r, empty_map, m.in_b[di]) {
                                                b_off = m.in_b[di]
                                                idx_b_ok = true
                                            } else if m.in_b[di] == iv_v && licm_vreg_is_inv(m, cfg, r, empty_map, m.in_a[di]) {
                                                b_off = m.in_a[di]
                                                idx_b_ok = true
                                            }
                                        }
                                    }

                                    let inv_ok = acc_ok && idx_c_ok && idx_b_ok && alpha_v >= 0 &&
                                        licm_vreg_is_inv(m, cfg, r, empty_map, c_ptr) &&
                                        licm_vreg_is_inv(m, cfg, r, empty_map, b_ptr) &&
                                        licm_vreg_is_inv(m, cfg, r, empty_map, alpha_v)

                                    // Verify all bounds checks & sadd_ovf checks match {idx_c, idx_b, iv+1}
                                    var guards_ok = inv_ok
                                    var bchk_is_b = Vec[i64].with_capacity(bchk_idx.len())
                                    var ci: i64 = 0
                                    while ci < bchk_idx.len() && guards_ok {
                                        let bix = bchk_idx[ci]
                                        let bln = bchk_len[ci]
                                        if !licm_vreg_is_inv(m, cfg, r, empty_map, bln) {
                                            guards_ok = false
                                        } else if bix == idx_c {
                                            bchk_is_b.push(0)
                                        } else if bix == idx_b {
                                            bchk_is_b.push(1)
                                        } else {
                                            guards_ok = false
                                        }
                                        ci += 1
                                    }

                                    var has_c_ovf = false
                                    var has_b_ovf = false
                                    var oi: i64 = 0
                                    while oi < ovf_a.len() && guards_ok {
                                        let oa = ovf_a[oi]
                                        let ob = ovf_b[oi]
                                        let is_iv1 = (oa == iv_v && mir_is_const_i64(m, ob) && mir_const_i64_val(m, ob) == 1) ||
                                                     (ob == iv_v && mir_is_const_i64(m, oa) && mir_const_i64_val(m, oa) == 1)
                                        let is_coff = c_off >= 0 && ((oa == c_off && ob == iv_v) || (ob == c_off && oa == iv_v))
                                        let is_boff = b_off >= 0 && ((oa == b_off && ob == iv_v) || (ob == b_off && oa == iv_v))
                                        if is_coff { has_c_ovf = true }
                                        else if is_boff { has_b_ovf = true }
                                        else if !is_iv1 { guards_ok = false }
                                        oi += 1
                                    }

                                    // Verify no body-defined vreg is used outside body_bbs (except iv_next in iv_phi)
                                    if guards_ok {
                                        var ur: i64 = 0
                                        while ur < n_rpo && guards_ok {
                                            let ubb = cfg.rpo[ur]
                                            if !body_set.contains(ubb) {
                                                var ui = m.bb_first[ubb]
                                                while ui >= 0 {
                                                    if ui != iv_phi {
                                                        let uop = m.in_op[ui]
                                                        let umask = mir_op_vreg_mask(uop)
                                                        if (umask & 1) != 0 && body_defs.contains(m.in_a[ui]) { guards_ok = false; break }
                                                        if (umask & 2) != 0 && body_defs.contains(m.in_b[ui]) { guards_ok = false; break }
                                                        if (umask & 4) != 0 && body_defs.contains(m.in_c[ui]) { guards_ok = false; break }
                                                        if (umask & 8) != 0 {
                                                            let ast = m.in_aux_start[ui]
                                                            let aln = m.in_aux_len[ui]
                                                            var ak: i64 = 0
                                                            while ak < aln {
                                                                let av = if uop == MOP_PHI { m.aux_b[ast + ak] } else { m.aux_a[ast + ak] }
                                                                if body_defs.contains(av) { guards_ok = false; break }
                                                                ak += 1
                                                            }
                                                        }
                                                    }
                                                    ui = m.in_next[ui]
                                                }
                                            }
                                            ur += 1
                                        }
                                    }

                                    if guards_ok {
                                        let iv_init = phi_find_val(m, iv_phi, pre_bb)
                                        let v_g0 = mir_add_bb(mut m, fid)
                                        let _ = mir_redirect_term(mut m, pre_bb, hdr, v_g0)
                                        done_hdrs.insert(hdr, 1)

                                        var fail_bbs = Vec[i64].with_capacity(12)
                                        var gcur = v_g0
                                        let c0 = mir_new_vreg(mut m, MT_I64)
                                        let c4 = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, gcur, MOP_CONST_I64, MT_I64, 0, c0, -1, -1, -1, 0)
                                        let _ = mir_emit(mut m, gcur, MOP_CONST_I64, MT_I64, 0, c4, -1, -1, -1, 4)

                                        // 1. iv_init >= 0
                                        let g_lim = mir_add_bb(mut m, fid)
                                        fail_bbs.push(gcur)
                                        let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, iv_init, c0, -1, mir_pack_bb_pair(g_lim, hdr))
                                        gcur = g_lim

                                        // 2. limit > iv_init && (limit - iv_init) >= 4
                                        let g_cnt = mir_add_bb(mut m, fid)
                                        fail_bbs.push(gcur)
                                        let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SGT, -1, limit_v, iv_init, -1, mir_pack_bb_pair(g_cnt, hdr))
                                        gcur = g_cnt

                                        let cnt_v = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, gcur, MOP_SUB, MT_I64, 0, cnt_v, limit_v, iv_init, -1, 0)
                                        let g_offs = mir_add_bb(mut m, fid)
                                        fail_bbs.push(gcur)
                                        let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, cnt_v, c4, -1, mir_pack_bb_pair(g_offs, hdr))
                                        gcur = g_offs

                                        // 3. Non-negative offsets & optional signed-add non-overflow
                                        let cmax = mir_new_vreg(mut m, MT_I64)
                                        if has_c_ovf || has_b_ovf {
                                            let _ = mir_emit(mut m, gcur, MOP_CONST_I64, MT_I64, 0, cmax, -1, -1, -1, 9223372036854775807)
                                        }
                                        if c_off >= 0 {
                                            let gn = mir_add_bb(mut m, fid)
                                            fail_bbs.push(gcur)
                                            let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, c_off, c0, -1, mir_pack_bb_pair(gn, hdr))
                                            gcur = gn
                                            if has_c_ovf {
                                                let rem_max = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit(mut m, gcur, MOP_SUB, MT_I64, 0, rem_max, cmax, limit_v, -1, 0)
                                                let gn2 = mir_add_bb(mut m, fid)
                                                fail_bbs.push(gcur)
                                                let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SLE, -1, c_off, rem_max, -1, mir_pack_bb_pair(gn2, hdr))
                                                gcur = gn2
                                            }
                                        }
                                        if b_off >= 0 {
                                            let gn = mir_add_bb(mut m, fid)
                                            fail_bbs.push(gcur)
                                            let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, b_off, c0, -1, mir_pack_bb_pair(gn, hdr))
                                            gcur = gn
                                            if has_b_ovf {
                                                let rem_max = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit(mut m, gcur, MOP_SUB, MT_I64, 0, rem_max, cmax, limit_v, -1, 0)
                                                let gn2 = mir_add_bb(mut m, fid)
                                                fail_bbs.push(gcur)
                                                let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SLE, -1, b_off, rem_max, -1, mir_pack_bb_pair(gn2, hdr))
                                                gcur = gn2
                                            }
                                        }

                                        // 4. Overflow-free bounds guards for every original bounds check
                                        ci = 0
                                        while ci < bchk_len.len() {
                                            let bln = bchk_len[ci]
                                            let off = if bchk_is_b[ci] != 0 { b_off } else { c_off }
                                            // Require bln >= 0 (safe fast-path restriction of unsigned ult)
                                            let gn0 = mir_add_bb(mut m, fid)
                                            fail_bbs.push(gcur)
                                            let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SGE, -1, bln, c0, -1, mir_pack_bb_pair(gn0, hdr))
                                            gcur = gn0
                                            if off >= 0 {
                                                let gn1 = mir_add_bb(mut m, fid)
                                                fail_bbs.push(gcur)
                                                let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SLE, -1, off, bln, -1, mir_pack_bb_pair(gn1, hdr))
                                                gcur = gn1
                                                let slack = mir_new_vreg(mut m, MT_I64)
                                                let _ = mir_emit(mut m, gcur, MOP_SUB, MT_I64, 0, slack, bln, off, -1, 0)
                                                let gn2 = mir_add_bb(mut m, fid)
                                                fail_bbs.push(gcur)
                                                let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SLE, -1, limit_v, slack, -1, mir_pack_bb_pair(gn2, hdr))
                                                gcur = gn2
                                            } else {
                                                let gn1 = mir_add_bb(mut m, fid)
                                                fail_bbs.push(gcur)
                                                let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_SLE, -1, limit_v, bln, -1, mir_pack_bb_pair(gn1, hdr))
                                                gcur = gn1
                                            }
                                            ci += 1
                                        }

                                        // 5. Exact non-aliasing guard on [c_start, c_start + cnt*8) vs [b_start, b_start + cnt*8)
                                        var c_idx0 = iv_init
                                        if c_off >= 0 {
                                            c_idx0 = mir_new_vreg(mut m, MT_I64)
                                            let _ = mir_emit(mut m, gcur, MOP_ADD, MT_I64, 0, c_idx0, c_off, iv_init, -1, 0)
                                        }
                                        var b_idx0 = iv_init
                                        if b_off >= 0 {
                                            b_idx0 = mir_new_vreg(mut m, MT_I64)
                                            let _ = mir_emit(mut m, gcur, MOP_ADD, MT_I64, 0, b_idx0, b_off, iv_init, -1, 0)
                                        }
                                        let c_start = mir_new_vreg(mut m, MT_PTR)
                                        let b_start = mir_new_vreg(mut m, MT_PTR)
                                        let _ = mir_emit(mut m, gcur, MOP_LEA, MT_PTR, 0, c_start, c_ptr, c_idx0, 8, 0)
                                        let _ = mir_emit(mut m, gcur, MOP_LEA, MT_PTR, 0, b_start, b_ptr, b_idx0, 8, 0)
                                        let c3 = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, gcur, MOP_CONST_I64, MT_I64, 0, c3, -1, -1, -1, 3)
                                        let byte_len = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, gcur, MOP_SHL, MT_I64, 0, byte_len, cnt_v, c3, -1, 0)
                                        let d_cb = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, gcur, MOP_SUB, MT_I64, 0, d_cb, c_start, b_start, -1, 0)

                                        let g_alias1 = mir_add_bb(mut m, fid)
                                        let g_alias2 = mir_add_bb(mut m, fid)
                                        let v_prep = mir_add_bb(mut m, fid)
                                        let v16_hdr = mir_add_bb(mut m, fid)
                                        let v16_body = mir_add_bb(mut m, fid)
                                        let v4_hdr = mir_add_bb(mut m, fid)
                                        let v4_body = mir_add_bb(mut m, fid)
                                        done_hdrs.insert(v16_hdr, 1)
                                        done_hdrs.insert(v4_hdr, 1)

                                        // Exact same address (d_cb == 0) is lane-independent -> safe!
                                        let _ = mir_emit(mut m, gcur, MOP_BR_ICMP, MT_VOID, CC_EQ, -1, d_cb, c0, -1, mir_pack_bb_pair(v_prep, g_alias1))
                                        // Otherwise require |c_start - b_start| >= byte_len via unsigned diff checks
                                        fail_bbs.push(g_alias1)
                                        let _ = mir_emit(mut m, g_alias1, MOP_BR_ICMP, MT_VOID, CC_UGE, -1, d_cb, byte_len, -1, mir_pack_bb_pair(g_alias2, hdr))
                                        let d_bc = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, g_alias2, MOP_SUB, MT_I64, 0, d_bc, b_start, c_start, -1, 0)
                                        fail_bbs.push(g_alias2)
                                        let _ = mir_emit(mut m, g_alias2, MOP_BR_ICMP, MT_VOID, CC_UGE, -1, d_bc, byte_len, -1, mir_pack_bb_pair(v_prep, hdr))

                                        // v_prep: splat (+/-)alpha and compute 16-wide & 4-wide end pointers
                                        var alpha_eff = alpha_v
                                        if is_sub {
                                            alpha_eff = mir_new_vreg(mut m, MT_F64)
                                            let _ = mir_emit(mut m, v_prep, MOP_FNEG, MT_F64, 0, alpha_eff, alpha_v, -1, -1, 0)
                                        }
                                        let valpha = mir_new_vreg(mut m, MT_V256)
                                        let _ = mir_emit(mut m, v_prep, MOP_VSPLAT, MT_V256, VSUB_F64X4, valpha, alpha_eff, -1, -1, 0)
                                        let cm16 = mir_new_vreg(mut m, MT_I64)
                                        let cm4 = mir_new_vreg(mut m, MT_I64)
                                        let c128 = mir_new_vreg(mut m, MT_I64)
                                        let c32 = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, cm16, -1, -1, -1, -16)
                                        let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, cm4, -1, -1, -1, -4)
                                        let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, c128, -1, -1, -1, 128)
                                        let _ = mir_emit(mut m, v_prep, MOP_CONST_I64, MT_I64, 0, c32, -1, -1, -1, 32)
                                        let cnt16 = mir_new_vreg(mut m, MT_I64)
                                        let cnt4 = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, v_prep, MOP_AND, MT_I64, 0, cnt16, cnt_v, cm16, -1, 0)
                                        let _ = mir_emit(mut m, v_prep, MOP_AND, MT_I64, 0, cnt4, cnt_v, cm4, -1, 0)
                                        let c_end16 = mir_new_vreg(mut m, MT_PTR)
                                        let c_end4 = mir_new_vreg(mut m, MT_PTR)
                                        let _ = mir_emit(mut m, v_prep, MOP_LEA, MT_PTR, 0, c_end16, c_start, cnt16, 8, 0)
                                        let _ = mir_emit(mut m, v_prep, MOP_LEA, MT_PTR, 0, c_end4, c_start, cnt4, 8, 0)
                                        let iv_after = mir_new_vreg(mut m, MT_I64)
                                        let _ = mir_emit(mut m, v_prep, MOP_ADD, MT_I64, 0, iv_after, iv_init, cnt4, -1, 0)
                                        let _ = mir_emit(mut m, v_prep, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, v16_hdr)

                                        // v16_hdr: 16-wide (4 x f64x4) unrolled main vector loop
                                        let pc16 = mir_new_vreg(mut m, MT_PTR)
                                        let pb16 = mir_new_vreg(mut m, MT_PTR)
                                        let pc16_nxt = mir_new_vreg(mut m, MT_PTR)
                                        let pb16_nxt = mir_new_vreg(mut m, MT_PTR)
                                        var bbs16 = Vec[i64].with_capacity(2)
                                        bbs16.push(v_prep); bbs16.push(v16_body)
                                        var vc16 = Vec[i64].with_capacity(2)
                                        vc16.push(c_start); vc16.push(pc16_nxt)
                                        var vb16 = Vec[i64].with_capacity(2)
                                        vb16.push(b_start); vb16.push(pb16_nxt)
                                        let _ = mir_emit_phi(mut m, v16_hdr, MT_PTR, pc16, bbs16, vc16)
                                        let _ = mir_emit_phi(mut m, v16_hdr, MT_PTR, pb16, bbs16, vb16)
                                        let _ = mir_emit(mut m, v16_hdr, MOP_BR_ICMP, MT_VOID, CC_NE, -1, pc16, c_end16, -1, mir_pack_bb_pair(v16_body, v4_hdr))

                                        axpy_emit_vec_chunk(mut m, v16_body, pc16, pb16, valpha, 0)
                                        axpy_emit_vec_chunk(mut m, v16_body, pc16, pb16, valpha, 32)
                                        axpy_emit_vec_chunk(mut m, v16_body, pc16, pb16, valpha, 64)
                                        axpy_emit_vec_chunk(mut m, v16_body, pc16, pb16, valpha, 96)
                                        let _ = mir_emit(mut m, v16_body, MOP_ADD, MT_PTR, 0, pc16_nxt, pc16, c128, -1, 0)
                                        let _ = mir_emit(mut m, v16_body, MOP_ADD, MT_PTR, 0, pb16_nxt, pb16, c128, -1, 0)
                                        let _ = mir_emit(mut m, v16_body, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, v16_hdr)

                                        // v4_hdr: 4-wide (1 x f64x4) vector cleanup loop
                                        let pc4 = mir_new_vreg(mut m, MT_PTR)
                                        let pb4 = mir_new_vreg(mut m, MT_PTR)
                                        let pc4_nxt = mir_new_vreg(mut m, MT_PTR)
                                        let pb4_nxt = mir_new_vreg(mut m, MT_PTR)
                                        var bbs4 = Vec[i64].with_capacity(2)
                                        bbs4.push(v16_hdr); bbs4.push(v4_body)
                                        var vc4 = Vec[i64].with_capacity(2)
                                        vc4.push(pc16); vc4.push(pc4_nxt)
                                        var vb4 = Vec[i64].with_capacity(2)
                                        vb4.push(pb16); vb4.push(pb4_nxt)
                                        let _ = mir_emit_phi(mut m, v4_hdr, MT_PTR, pc4, bbs4, vc4)
                                        let _ = mir_emit_phi(mut m, v4_hdr, MT_PTR, pb4, bbs4, vb4)
                                        let _ = mir_emit(mut m, v4_hdr, MOP_BR_ICMP, MT_VOID, CC_NE, -1, pc4, c_end4, -1, mir_pack_bb_pair(v4_body, hdr))

                                        axpy_emit_vec_chunk(mut m, v4_body, pc4, pb4, valpha, 0)
                                        let _ = mir_emit(mut m, v4_body, MOP_ADD, MT_PTR, 0, pc4_nxt, pc4, c32, -1, 0)
                                        let _ = mir_emit(mut m, v4_body, MOP_ADD, MT_PTR, 0, pb4_nxt, pb4, c32, -1, 0)
                                        let _ = mir_emit(mut m, v4_body, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, v4_hdr)

                                        // Rewire scalar hdr PHI from pre_bb to {fail_bbs..., v4_hdr}
                                        let _ = phi_remove_pred_inst(mut m, iv_phi, pre_bb)
                                        var fi: i64 = 0
                                        while fi < fail_bbs.len() {
                                            phi_add_entry_inst(mut m, iv_phi, fail_bbs[fi], iv_init)
                                            fi += 1
                                        }
                                        phi_add_entry_inst(mut m, iv_phi, v4_hdr, iv_after)

                                        vectorized += 1
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        r += 1
    }

    vectorized
}

/// Scalar-promotes `(data, len, cap)` of a stack-allocated `Vec` header inside a
/// `v.push(val)` loop into SSA PHIs, flushing `len` only on loop exit or before
/// the cold `grace_vec_grow` slow path!
pub fn opt_vec_push_promote(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var promoted: i64 = 0

    var pass: i64 = 0
    while pass < 4 {
        pass += 1
        let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
        let n_rpo = cfg.n_rpo
        if n_rpo <= 4 { break }
        var did_one = false

        var r: i64 = 1
        while r < n_rpo && !did_one {
            let hdr = cfg.rpo[r]
            if cfg.is_loop_hdr[r] != 0 && cfg.pred_len[r] == 2 {
                // Collect natural loop blocks
                var in_loop = Vec[i64].zeroed(n_rpo)
                var work = Vec[i64].with_capacity(n_rpo)
                in_loop[r] = 1
                let ps = cfg.pred_start[r]
                var latch_r: i64 = -1
                var pre_r: i64 = -1
                var pk: i64 = 0
                while pk < 2 {
                    let u = cfg.preds[ps + pk]
                    if mir_dominates(cfg, r, u) {
                        latch_r = u
                        if in_loop[u] == 0 { in_loop[u] = 1; work.push(u) }
                    } else {
                        pre_r = u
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
                        if in_loop[p] == 0 { in_loop[p] = 1; work.push(p) }
                        ck += 1
                    }
                }

                // Match exact 5-block push loop: hdr -> body -> {grow, fast} -> latch -> hdr,
                // with single exit `hdr -> exit_bb`.
                let hterm = m.bb_last[hdr]
                if latch_r >= 0 && pre_r >= 0 && hterm >= 0 && m.in_op[hterm] == MOP_BR_ICMP {
                    let pre_bb = cfg.rpo[pre_r]
                    let latch_bb = cfg.rpo[latch_r]
                    let htbb = mir_unpack_true_bb(m.in_imm[hterm])
                    let hfbb = mir_unpack_false_bb(m.in_imm[hterm])
                    let htr = cfg.bb_to_rpo.get_or(htbb, -1)
                    let hfr = cfg.bb_to_rpo.get_or(hfbb, -1)
                    var body_bb: i64 = -1
                    var exit_bb: i64 = -1
                    if htr >= 0 && in_loop[htr] != 0 && hfr >= 0 && in_loop[hfr] == 0 {
                        body_bb = htbb
                        exit_bb = hfbb
                    } else if hfr >= 0 && in_loop[hfr] != 0 && htr >= 0 && in_loop[htr] == 0 {
                        body_bb = hfbb
                        exit_bb = htbb
                    }

                    let pre_term = m.bb_last[pre_bb]
                    let lterm = m.bb_last[latch_bb]
                    if body_bb >= 0 && exit_bb >= 0 &&
                       pre_term >= 0 && m.in_op[pre_term] == MOP_JMP && m.in_imm[pre_term] == hdr &&
                       lterm >= 0 && m.in_op[lterm] == MOP_JMP && m.in_imm[lterm] == hdr
                    {
                        let bterm = m.bb_last[body_bb]
                        if bterm >= 0 && m.in_op[bterm] == MOP_BR_ICMP && m.in_sub[bterm] == CC_EQ {
                            let ld_len_v = m.in_a[bterm]
                            let ld_cap_v = m.in_b[bterm]
                            let grow_bb = mir_unpack_true_bb(m.in_imm[bterm])
                            let fast_bb = mir_unpack_false_bb(m.in_imm[bterm])
                            if ld_len_v >= 0 && ld_cap_v >= 0 &&
                               m.vreg_def[ld_len_v] >= 0 && m.vreg_def[ld_cap_v] >= 0
                            {
                                let dlen = m.vreg_def[ld_len_v]
                                let dcap = m.vreg_def[ld_cap_v]
                                if m.in_bb[dlen] == body_bb && m.in_bb[dcap] == body_bb &&
                                   m.in_op[dlen] == MOP_LOAD && m.in_sub[dlen] == MW_I64 && m.in_imm[dlen] == 8 &&
                                   m.in_op[dcap] == MOP_LOAD && m.in_sub[dcap] == MW_I64 && m.in_imm[dcap] == 16 &&
                                   m.in_a[dlen] == m.in_a[dcap]
                                {
                                    let vec_a = m.in_a[dlen]
                                    let da = if vec_a >= 0 { m.vreg_def[vec_a] } else { -1 }
                                    if da >= 0 && m.in_dead[da] == 0 && m.in_op[da] == MOP_ALLOCA && m.in_imm[da] >= 24 {
                                        // Verify grow_bb = `call grace_vec_grow(vec_a, val); jmp latch_bb`
                                        let g0 = m.bb_first[grow_bb]
                                        let gterm = m.bb_last[grow_bb]
                                        let grow_ok = g0 >= 0 && gterm >= 0 && m.in_next[g0] == gterm &&
                                            m.in_op[gterm] == MOP_JMP && m.in_imm[gterm] == latch_bb &&
                                            m.in_op[g0] == MOP_CALL && m.in_aux_len[g0] == 2 &&
                                            m.aux_a[m.in_aux_start[g0]] == vec_a &&
                                            str.ends_with(m.fn_names.get(m.in_imm[g0]), "grace_vec_grow")

                                        // Verify fast_bb = `data=[a]; store_idx [data+len*8], val; len1=len+1; store [a+8], len1; jmp latch_bb`
                                        let f0 = m.bb_first[fast_bb]
                                        let f1 = if f0 >= 0 { m.in_next[f0] } else { -1 }
                                        let f2 = if f1 >= 0 { m.in_next[f1] } else { -1 }
                                        let f3 = if f2 >= 0 { m.in_next[f2] } else { -1 }
                                        let fterm = m.bb_last[fast_bb]
                                        let fast_ok = f0 >= 0 && f1 >= 0 && f2 >= 0 && f3 >= 0 && fterm >= 0 &&
                                            m.in_next[f3] == fterm && m.in_op[fterm] == MOP_JMP && m.in_imm[fterm] == latch_bb &&
                                            m.in_op[f0] == MOP_LOAD && m.in_sub[f0] == MW_I64 && m.in_a[f0] == vec_a && m.in_imm[f0] == 0 &&
                                            m.in_op[f1] == MOP_STORE_IDX && m.in_a[f1] == m.in_dst[f0] && m.in_b[f1] == ld_len_v &&
                                            m.in_op[f2] == MOP_ADD && m.in_a[f2] == ld_len_v &&
                                            m.in_op[f3] == MOP_STORE && m.in_sub[f3] == MW_I64 && m.in_a[f3] == vec_a &&
                                            m.in_imm[f3] == 8 && m.in_b[f3] == m.in_dst[f2]

                                        // Verify loop has ONLY these 5 blocks and NO other uses of `vec_a`
                                        var loop_clean = grow_ok && fast_ok
                                        var lcnt: i64 = 0
                                        var lr: i64 = 0
                                        while lr < n_rpo && loop_clean {
                                            if in_loop[lr] != 0 {
                                                lcnt += 1
                                                let lbb = cfg.rpo[lr]
                                                if lbb != hdr && lbb != body_bb && lbb != grow_bb && lbb != fast_bb && lbb != latch_bb {
                                                    loop_clean = false
                                                    break
                                                }
                                                var scan = m.bb_first[lbb]
                                                while scan >= 0 {
                                                    if scan != dlen && scan != dcap && scan != g0 && scan != f0 && scan != f3 {
                                                        let sop = m.in_op[scan]
                                                        let smask = mir_op_vreg_mask(sop)
                                                        if ((smask & 1) != 0 && m.in_a[scan] == vec_a) ||
                                                           ((smask & 2) != 0 && m.in_b[scan] == vec_a) ||
                                                           ((smask & 4) != 0 && m.in_c[scan] == vec_a) ||
                                                           sop == MOP_CALL || sop == MOP_CALL_IND || sop == MOP_CALL_EXT
                                                        {
                                                            loop_clean = false
                                                            break
                                                        }
                                                    }
                                                    scan = m.in_next[scan]
                                                }
                                            }
                                            lr += 1
                                        }

                                        if loop_clean && lcnt == 5 {
                                            // 1. Preheader loads initial (data0, len0, cap0)
                                            let data0 = mir_new_vreg(mut m, MT_PTR)
                                            let len0 = mir_new_vreg(mut m, MT_I64)
                                            let cap0 = mir_new_vreg(mut m, MT_I64)
                                            let _ = mir_emit_before(mut m, pre_term, MOP_LOAD, MT_PTR, MW_I64, data0, vec_a, -1, -1, 0)
                                            let _ = mir_emit_before(mut m, pre_term, MOP_LOAD, MT_I64, MW_I64, len0, vec_a, -1, -1, 8)
                                            let _ = mir_emit_before(mut m, pre_term, MOP_LOAD, MT_I64, MW_I64, cap0, vec_a, -1, -1, 16)

                                            // 2. Allocate header PHIs (p_data, p_len, p_cap) and latch PHIs (j_data, j_len, j_cap)
                                            let p_data = mir_new_vreg(mut m, MT_PTR)
                                            let p_len = mir_new_vreg(mut m, MT_I64)
                                            let p_cap = mir_new_vreg(mut m, MT_I64)
                                            let j_data = mir_new_vreg(mut m, MT_PTR)
                                            let j_len = mir_new_vreg(mut m, MT_I64)
                                            let j_cap = mir_new_vreg(mut m, MT_I64)

                                            var hbbs = Vec[i64].with_capacity(2)
                                            hbbs.push(pre_bb); hbbs.push(latch_bb)
                                            var hd_vals = Vec[i64].with_capacity(2); hd_vals.push(data0); hd_vals.push(j_data)
                                            var hl_vals = Vec[i64].with_capacity(2); hl_vals.push(len0); hl_vals.push(j_len)
                                            var hc_vals = Vec[i64].with_capacity(2); hc_vals.push(cap0); hc_vals.push(j_cap)
                                            let _ = mir_emit_phi(mut m, hdr, MT_PTR, p_data, hbbs, hd_vals)
                                            let _ = mir_emit_phi(mut m, hdr, MT_I64, p_len, hbbs, hl_vals)
                                            let _ = mir_emit_phi(mut m, hdr, MT_I64, p_cap, hbbs, hc_vals)

                                            // 3. Grow path: flush `p_len` before call, reload (g_data, g_len, g_cap) after call
                                            let _ = mir_emit_before(mut m, g0, MOP_STORE, MT_VOID, MW_I64, -1, vec_a, p_len, -1, 8)
                                            let g_data = mir_new_vreg(mut m, MT_PTR)
                                            let g_len = mir_new_vreg(mut m, MT_I64)
                                            let g_cap = mir_new_vreg(mut m, MT_I64)
                                            let _ = mir_emit_before(mut m, gterm, MOP_LOAD, MT_PTR, MW_I64, g_data, vec_a, -1, -1, 0)
                                            let _ = mir_emit_before(mut m, gterm, MOP_LOAD, MT_I64, MW_I64, g_len, vec_a, -1, -1, 8)
                                            let _ = mir_emit_before(mut m, gterm, MOP_LOAD, MT_I64, MW_I64, g_cap, vec_a, -1, -1, 16)

                                            // 4. Latch PHIs merge fast_bb `(p_data, len1, p_cap)` & grow_bb `(g_data, g_len, g_cap)`
                                            let len1 = m.in_dst[f2]
                                            var jbbs = Vec[i64].with_capacity(2)
                                            jbbs.push(fast_bb); jbbs.push(grow_bb)
                                            var jd_vals = Vec[i64].with_capacity(2); jd_vals.push(p_data); jd_vals.push(g_data)
                                            var jl_vals = Vec[i64].with_capacity(2); jl_vals.push(len1); jl_vals.push(g_len)
                                            var jc_vals = Vec[i64].with_capacity(2); jc_vals.push(p_cap); jc_vals.push(g_cap)
                                            let _ = mir_emit_phi(mut m, latch_bb, MT_PTR, j_data, jbbs, jd_vals)
                                            let _ = mir_emit_phi(mut m, latch_bb, MT_I64, j_len, jbbs, jl_vals)
                                            let _ = mir_emit_phi(mut m, latch_bb, MT_I64, j_cap, jbbs, jc_vals)

                                            // 5. Replace body/fast header loads with PHIs, remove per-iter `store [a+8], len1`,
                                            //    and invert `br_icmp eq len, cap, grow, fast` -> `br_icmp ne len, cap, fast, grow`
                                            //    so `fast_bb` falls through first in RPO (zero taken branch + pushed val does not cross grow call!)
                                            ic_to_copy(mut m, dlen, p_len)
                                            ic_to_copy(mut m, dcap, p_cap)
                                            ic_to_copy(mut m, f0, p_data)
                                            mir_remove_inst(mut m, f3)
                                            m.in_sub[bterm] = CC_NE
                                            m.in_imm[bterm] = mir_pack_bb_pair(fast_bb, grow_bb)

                                            // 6. Insert exit-flush block `hdr -> exit_flush -> exit_bb` storing `p_len`
                                            let exit_flush = mir_add_bb(mut m, fid)
                                            let _ = mir_emit(mut m, exit_flush, MOP_STORE, MT_VOID, MW_I64, -1, vec_a, p_len, -1, 8)
                                            let _ = mir_emit(mut m, exit_flush, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, exit_bb)
                                            let _ = mir_redirect_term(mut m, hdr, exit_bb, exit_flush)
                                            phi_replace_pred(mut m, exit_bb, hdr, exit_flush)

                                            let _ = opt_copy_prop(mut m, fid)
                                            promoted += 1
                                            did_one = true
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            r += 1
        }
        if !did_one { break }
    }

    promoted
}

// ===========================================================================
// 20. Pass 19: Sink `MOP_ICMP` / `MOP_AND` Adjacent to `MOP_SELECT` & `BR_ICMP`
//     (`opt_sink_cmp_for_select`)
// ===========================================================================

fn inst_uses_vreg(m: MirMod, iid: i64, v: i64) -> bool {
    let op = m.in_op[iid]
    let mask = mir_op_vreg_mask(op)
    if (mask & 1) != 0 && m.in_a[iid] == v { return true }
    if (mask & 2) != 0 && m.in_b[iid] == v { return true }
    if (mask & 4) != 0 && m.in_c[iid] == v { return true }
    if (mask & 8) != 0 {
        let st = m.in_aux_start[iid]
        let ln = m.in_aux_len[iid]
        var k: i64 = 0
        while k < ln {
            let av = if op == MOP_PHI { m.aux_b[st + k] } else { m.aux_a[st + k] }
            if av == v { return true }
            k += 1
        }
    }
    false
}

/// Sinks same-block `MOP_ICMP` immediately before its first `MOP_SELECT` user (when unused
/// in between) and sinks same-block `MOP_AND(x, imm)` immediately before `MOP_ICMP(v, 0)`
/// or `MOP_BR_ICMP(v, 0)`, enabling zero-flag-clobber `test + cmovcc` / `test + jcc` fusion!
pub fn opt_sink_cmp_for_select(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var sc = mir_scratch_new(m.bb_first.len(), 0)
    var fcfg = mir_fcfg_new()
    opt_sink_cmp_for_select_fast(mut m, fid, mut fcfg, mut sc)
}

fn opt_sink_cmp_for_select_fast(mut m: MirMod, fid: i64, mut fcfg: MirFastCfg, mut sc: MirScratch) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var moved: i64 = 0
    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
    var ri: i64 = 0
    while ri < fcfg.n_rpo {
        let bb = fcfg.rpo[ri]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            let nxt = m.in_next[iid]
            let op = m.in_op[iid]
            if op == MOP_SELECT {
                let cv = m.in_a[iid]
                if cv >= 0 && m.vreg_def[cv] >= 0 {
                    let dc = m.vreg_def[cv]
                    if m.in_dead[dc] == 0 && m.in_bb[dc] == bb && m.in_op[dc] == MOP_ICMP &&
                       m.in_next[dc] != iid
                    {
                        var scan = m.in_next[dc]
                        var ok = false
                        while scan >= 0 {
                            if scan == iid { ok = true; break }
                            if inst_uses_vreg(m, scan, cv) { break }
                            scan = m.in_next[scan]
                        }
                        if ok {
                            mir_move_inst_before(mut m, dc, iid)
                            moved += 1
                        }
                    }
                }
            }
            if op == MOP_ICMP || op == MOP_BR_ICMP {
                if (m.in_sub[iid] == CC_EQ || m.in_sub[iid] == CC_NE) &&
                   mir_is_const_i64(m, m.in_b[iid]) && mir_const_i64_val(m, m.in_b[iid]) == 0
                {
                    let av = m.in_a[iid]
                    if av >= 0 && m.vreg_def[av] >= 0 {
                        let da = m.vreg_def[av]
                        if m.in_dead[da] == 0 && m.in_bb[da] == bb && m.in_op[da] == MOP_AND &&
                           mir_is_const_i64(m, m.in_b[da]) && m.in_next[da] != iid
                        {
                            var scan = m.in_next[da]
                            var ok = false
                            while scan >= 0 {
                                if scan == iid { ok = true; break }
                                if inst_uses_vreg(m, scan, av) { break }
                                scan = m.in_next[scan]
                            }
                            if ok {
                                mir_move_inst_before(mut m, da, iid)
                                moved += 1
                            }
                        }
                    }
                }
            }
            iid = nxt
        }
        ri += 1
    }
    moved
}

/// Runs Grace's SSA optimizing pipeline across all functions in `m`:
///   - `opt_level == 0`: `mir_mem2reg` + `opt_analyze_leaf`
///   - `opt_level == 1`: `mir_mem2reg` + `copy_prop` + `sccp` + `instcombine`
///                       + `dce` + `cfg_simplify` + `analyze_leaf`
///   - `opt_level >= 2`: `mir_mem2reg` -> `tco_to_loop` + `accum_tco` -> `inline`
///                       -> SSA scalar/loop/vector optimization rounds -> `analyze_leaf`
/// Contracts single-use `fadd(fmul(a, b), c)` -> `MOP_FFMA(a, b, c)` and
/// `vadd(vmul(a, b), c)` -> `MOP_VFMA(a, b, c)` on `f64`/`f32` and float SIMD vectors
/// inside hot functions at `-O3`.
pub fn opt_fuse_fma(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    // Fast pre-check: find candidate FADD/VADD whose operand is same-block FMUL/VMUL (zero allocs if none!)
    var has_cand = false
    var pbb = m.fn_bb_first[fid]
    while pbb >= 0 && !has_cand {
        if m.bb_dead[pbb] == 0 {
            var pi = m.bb_first[pbb]
            while pi >= 0 {
                let op = m.in_op[pi]
                if (op == MOP_FADD && (m.in_ty[pi] == MT_F64 || m.in_ty[pi] == MT_F32)) ||
                   (op == MOP_VADD && m.in_sub[pi] >= VSUB_F32X4)
                {
                    has_cand = true
                    break
                }
                pi = m.in_next[pi]
            }
        }
        pbb = m.bb_fn_next[pbb]
    }
    if !has_cand { return 0 }

    let rpo = mir_fn_bbs(m, fid)
    if rpo.len() == 0 { return 0 }

    // Count uses ONLY for candidate FMUL/VMUL vregs in a compact HashMap (zero module-sized alloc!)
    var use_cnt = HashMap.with_capacity(32)
    var ri: i64 = 0
    while ri < rpo.len() {
        let bb = rpo[ri]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            if op == MOP_FADD && (m.in_ty[iid] == MT_F64 || m.in_ty[iid] == MT_F32) {
                let va = m.in_a[iid]
                let vb = m.in_b[iid]
                if va >= 0 && m.vreg_def[va] >= 0 && m.in_op[m.vreg_def[va]] == MOP_FMUL { use_cnt.insert(va, 0) }
                if vb >= 0 && m.vreg_def[vb] >= 0 && m.in_op[m.vreg_def[vb]] == MOP_FMUL { use_cnt.insert(vb, 0) }
            } else if op == MOP_VADD && m.in_sub[iid] >= VSUB_F32X4 {
                let va = m.in_a[iid]
                let vb = m.in_b[iid]
                if va >= 0 && m.vreg_def[va] >= 0 && m.in_op[m.vreg_def[va]] == MOP_VMUL { use_cnt.insert(va, 0) }
                if vb >= 0 && m.vreg_def[vb] >= 0 && m.in_op[m.vreg_def[vb]] == MOP_VMUL { use_cnt.insert(vb, 0) }
            }
            iid = m.in_next[iid]
        }
        ri += 1
    }
    if use_cnt.is_empty() { return 0 }

    ri = 0
    while ri < rpo.len() {
        var iid = m.bb_first[rpo[ri]]
        while iid >= 0 {
            let op = m.in_op[iid]
            let mask = mir_op_vreg_mask(op)
            if (mask & 1) != 0 && m.in_a[iid] >= 0 && use_cnt.contains(m.in_a[iid]) {
                let v = m.in_a[iid]
                use_cnt.insert(v, use_cnt.get_or(v, 0) + 1)
            }
            if (mask & 2) != 0 && m.in_b[iid] >= 0 && use_cnt.contains(m.in_b[iid]) {
                let v = m.in_b[iid]
                use_cnt.insert(v, use_cnt.get_or(v, 0) + 1)
            }
            if (mask & 4) != 0 && m.in_c[iid] >= 0 && use_cnt.contains(m.in_c[iid]) {
                let v = m.in_c[iid]
                use_cnt.insert(v, use_cnt.get_or(v, 0) + 1)
            }
            if (mask & 8) != 0 {
                let ast = m.in_aux_start[iid]
                let aln = m.in_aux_len[iid]
                var ak: i64 = 0
                while ak < aln {
                    let av = if op == MOP_PHI { m.aux_b[ast + ak] } else { m.aux_a[ast + ak] }
                    if av >= 0 && use_cnt.contains(av) { use_cnt.insert(av, use_cnt.get_or(av, 0) + 1) }
                    ak += 1
                }
            }
            iid = m.in_next[iid]
        }
        ri += 1
    }

    var fused: i64 = 0
    ri = 0
    while ri < rpo.len() {
        let bb = rpo[ri]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            if op == MOP_FADD && (m.in_ty[iid] == MT_F64 || m.in_ty[iid] == MT_F32) {
                let va = m.in_a[iid]
                let vb = m.in_b[iid]
                var mul_iid: i64 = -1
                var acc_v: i64 = -1
                if vb >= 0 && use_cnt.get_or(vb, 0) == 1 && m.vreg_def[vb] >= 0 {
                    let db = m.vreg_def[vb]
                    if m.in_dead[db] == 0 && m.in_bb[db] == bb && m.in_op[db] == MOP_FMUL && m.in_ty[db] == m.in_ty[iid] {
                        mul_iid = db; acc_v = va
                    }
                }
                if mul_iid < 0 && va >= 0 && use_cnt.get_or(va, 0) == 1 && m.vreg_def[va] >= 0 {
                    let da = m.vreg_def[va]
                    if m.in_dead[da] == 0 && m.in_bb[da] == bb && m.in_op[da] == MOP_FMUL && m.in_ty[da] == m.in_ty[iid] {
                        mul_iid = da; acc_v = vb
                    }
                }
                if mul_iid >= 0 && acc_v >= 0 {
                    m.in_op[iid] = MOP_FFMA
                    m.in_a[iid] = m.in_a[mul_iid]
                    m.in_b[iid] = m.in_b[mul_iid]
                    m.in_c[iid] = acc_v
                    mir_remove_inst(mut m, mul_iid)
                    fused += 1
                }
            } else if op == MOP_VADD {
                let sub = m.in_sub[iid]
                if sub == VSUB_F32X4 || sub == VSUB_F32X8 || sub == VSUB_F64X2 || sub == VSUB_F64X4 {
                    let va = m.in_a[iid]
                    let vb = m.in_b[iid]
                    var mul_iid: i64 = -1
                    var acc_v: i64 = -1
                    if vb >= 0 && use_cnt.get_or(vb, 0) == 1 && m.vreg_def[vb] >= 0 {
                        let db = m.vreg_def[vb]
                        if m.in_dead[db] == 0 && m.in_bb[db] == bb && m.in_op[db] == MOP_VMUL && m.in_sub[db] == sub {
                            mul_iid = db; acc_v = va
                        }
                    }
                    if mul_iid < 0 && va >= 0 && use_cnt.get_or(va, 0) == 1 && m.vreg_def[va] >= 0 {
                        let da = m.vreg_def[va]
                        if m.in_dead[da] == 0 && m.in_bb[da] == bb && m.in_op[da] == MOP_VMUL && m.in_sub[da] == sub {
                            mul_iid = da; acc_v = vb
                        }
                    }
                    if mul_iid >= 0 && acc_v >= 0 {
                        m.in_op[iid] = MOP_VFMA
                        m.in_a[iid] = m.in_a[mul_iid]
                        m.in_b[iid] = m.in_b[mul_iid]
                        m.in_c[iid] = acc_v
                        mir_remove_inst(mut m, mul_iid)
                        fused += 1
                    }
                }
            }
            iid = m.in_next[iid]
        }
        ri += 1
    }
    fused
}

// Intra-block scalar/vector store-to-load forwarding & dead-store elimination
// for small constant-offset fresh disjoint `f64` buffers (`N <= 8` elements).
// Eliminates mixed-width (32B/16B/8B) store-to-load forwarding (STLF) stalls
// both within the loop body and across loop iterations by promoting dirty
// vector-touched lanes to SSA values and flushing once at block exit matching
// the block's initial 32-byte `vload.f64x4` width.
fn slp_emit_pack4_before(mut m: MirMod, before_iid: i64, v0: i64, v1: i64, v2: i64, v3: i64) -> i64 {
    let s0 = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit_before(mut m, before_iid, MOP_VSPLAT, MT_V256, VSUB_F64X4, s0, v0, -1, -1, 0)
    let s1 = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit_before(mut m, before_iid, MOP_VINSERT, MT_V256, VSUB_F64X4, s1, s0, v1, -1, 1)
    let s2 = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit_before(mut m, before_iid, MOP_VINSERT, MT_V256, VSUB_F64X4, s2, s1, v2, -1, 2)
    let s3 = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit_before(mut m, before_iid, MOP_VINSERT, MT_V256, VSUB_F64X4, s3, s2, v3, -1, 3)
    s3
}

pub fn opt_vec_buf_sroa(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    // Fast pre-check: pass strictly requires a VLOAD.f64x4 in some live block
    var has_v4 = false
    var pbb = m.fn_bb_first[fid]
    while pbb >= 0 && !has_v4 {
        if m.bb_dead[pbb] == 0 {
            var pi = m.bb_first[pbb]
            while pi >= 0 {
                if m.in_op[pi] == MOP_VLOAD && m.in_sub[pi] == VSUB_F64X4 {
                    has_v4 = true
                    break
                }
                pi = m.in_next[pi]
            }
        }
        pbb = m.bb_fn_next[pbb]
    }
    if !has_v4 { return 0 }

    let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
    let n_rpo = cfg.n_rpo
    if n_rpo == 0 { return 0 }

    var total_rewrites: i64 = 0
    var made_copy = false

    var r: i64 = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        if cfg.loop_depth[r] > 0 {
            // Check block is free of calls/traps/unknown memory writes
            var blk_safe = true
            var fresh_bases = Vec[i64].with_capacity(8)
            var base_seen = HashMap.with_capacity(16)
            var iid = m.bb_first[bb]
            while iid >= 0 {
                let op = m.in_op[iid]
                if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT ||
                   op == MOP_SYSCALL || op == MOP_TAILCALL || op == MOP_TAILCALL_IND ||
                   op == MOP_TRAP || op == MOP_FIBER_SWAP || op == MOP_FENCE ||
                   op == MOP_MEMCPY || op == MOP_MEMSET || op == MOP_MEMMOVE ||
                   (op >= MOP_ATOMIC_LOAD && op <= MOP_ATOMIC_XOR) ||
                   op == MOP_SDIV || op == MOP_SREM || op == MOP_UDIV || op == MOP_UREM ||
                   (op == MOP_VDIV && m.in_sub[iid] < VSUB_F32X4)
                {
                    blk_safe = false
                    break
                }
                if op == MOP_STORE_IDX {
                    blk_safe = false
                    break
                }
                if op == MOP_STORE || op == MOP_VSTORE {
                    let wb = m.in_a[iid]
                    if !slp_is_fresh_alloc(m, wb) {
                        blk_safe = false
                        break
                    }
                    if !base_seen.contains(wb) {
                        base_seen.insert(wb, 1)
                        fresh_bases.push(wb)
                    }
                }
                iid = m.in_next[iid]
            }

            if blk_safe && fresh_bases.len() > 0 {
                var bi: i64 = 0
                while bi < fresh_bases.len() {
                    let pbase = fresh_bases[bi]
                    // Validate every use of `pbase` in `bb` is an aligned f64/f64x2/f64x4 load/store in lanes 0..7
                    var p_ok = true
                    var in_vec_lane = Vec[i64].zeroed(8)
                    var first_v4_off: i64 = -1
                    var first_v2_off: i64 = -1
                    var vstore_cnt: i64 = 0
                    var sstore_cnt: i64 = 0
                    var any_vec = false

                    iid = m.bb_first[bb]
                    while iid >= 0 {
                        let op = m.in_op[iid]
                        let mask = mir_op_vreg_mask(op)
                        let uses_b = (mask & 2) != 0 && m.in_b[iid] == pbase
                        let uses_c = (mask & 4) != 0 && m.in_c[iid] == pbase
                        var uses_aux = false
                        if (mask & 8) != 0 {
                            let ast = m.in_aux_start[iid]
                            let aln = m.in_aux_len[iid]
                            var ak: i64 = 0
                            while ak < aln {
                                let av = if op == MOP_PHI { m.aux_b[ast + ak] } else { m.aux_a[ast + ak] }
                                if av == pbase { uses_aux = true; break }
                                ak += 1
                            }
                        }
                        if uses_b || uses_c || uses_aux {
                            p_ok = false
                            break
                        }
                        if (mask & 1) != 0 && m.in_a[iid] == pbase {
                            let disp = m.in_imm[iid]
                            if disp < 0 || (disp & 7) != 0 { p_ok = false; break }
                            let lane = disp >> 3
                            if op == MOP_LOAD && m.in_sub[iid] == MW_F64 && lane < 8 {
                                // ok
                            } else if op == MOP_STORE && m.in_sub[iid] == MW_F64 && lane < 8 {
                                sstore_cnt += 1
                            } else if (op == MOP_VLOAD || op == MOP_VSTORE) && m.in_sub[iid] == VSUB_F64X2 && lane + 2 <= 8 {
                                any_vec = true
                                in_vec_lane[lane] = 1
                                in_vec_lane[lane + 1] = 1
                                if op == MOP_VLOAD && first_v2_off < 0 { first_v2_off = lane }
                                if op == MOP_VSTORE { vstore_cnt += 1 }
                            } else if (op == MOP_VLOAD || op == MOP_VSTORE) && m.in_sub[iid] == VSUB_F64X4 && lane + 4 <= 8 {
                                any_vec = true
                                in_vec_lane[lane] = 1
                                in_vec_lane[lane + 1] = 1
                                in_vec_lane[lane + 2] = 1
                                in_vec_lane[lane + 3] = 1
                                if op == MOP_VLOAD && first_v4_off < 0 { first_v4_off = lane }
                                if op == MOP_VSTORE { vstore_cnt += 1 }
                            } else {
                                p_ok = false
                                break
                            }
                        }
                        iid = m.in_next[iid]
                    }

                    // Check if `pbase` has a `vload.f64x4` at `first_v4_off`, no `vstore`, and >=4 scalar
                    // stores covering `first_v4_off..first_v4_off+3` (e.g. `x, y, z` updated at loop tail).
                    // Coalesces the 4 scalar stores into a matching 32-byte `vstore.f64x4` — and when they
                    // form a 4-wide AXPY (`a[k] = a[k] + scale * b[k]`), SLP-vectorizes them directly into
                    // `vload.f64x4` + `vfma.f64x4` + `vstore.f64x4` (plus a free 32B coalescing writeback
                    // for `b` if `b` also has a `vload.f64x4` at `first_v4_off` after scalar writes!).
                    var scalar_write_in_vec: i64 = 0
                    if p_ok && any_vec {
                        iid = m.bb_first[bb]
                        while iid >= 0 {
                            if m.in_op[iid] == MOP_STORE && m.in_a[iid] == pbase {
                                let lane = m.in_imm[iid] >> 3
                                if in_vec_lane[lane] != 0 { scalar_write_in_vec += 1 }
                            }
                            iid = m.in_next[iid]
                        }
                    }
                    let coalesce_tail = p_ok && any_vec &&
                        first_v4_off >= 0 && vstore_cnt == 0 && scalar_write_in_vec >= 4

                    if coalesce_tail {
                        var cur_v = Vec[i64].zeroed(8)
                        var dirty = Vec[i64].zeroed(8)
                        var k: i64 = 0
                        while k < 8 { cur_v[k] = -1; k += 1 }

                        iid = m.bb_first[bb]
                        while iid >= 0 {
                            let nxt = m.in_next[iid]
                            let op = m.in_op[iid]
                            if (op == MOP_LOAD || op == MOP_STORE || op == MOP_VLOAD || op == MOP_VSTORE) &&
                               m.in_a[iid] == pbase
                            {
                                let lane = m.in_imm[iid] >> 3
                                if op == MOP_LOAD {
                                    if in_vec_lane[lane] != 0 && dirty[lane] != 0 && cur_v[lane] >= 0 {
                                        ic_to_copy(mut m, iid, cur_v[lane])
                                        made_copy = true
                                    }
                                } else if op == MOP_STORE {
                                    if in_vec_lane[lane] != 0 {
                                        cur_v[lane] = m.in_b[iid]
                                        dirty[lane] = 1
                                        mir_remove_inst(mut m, iid)
                                    }
                                } else if op == MOP_VLOAD {
                                    let w = if m.in_sub[iid] == VSUB_F64X4 { 4 } else { 2 }
                                    var any_dirty = false
                                    k = 0
                                    while k < w {
                                        if dirty[lane + k] != 0 { any_dirty = true; break }
                                        k += 1
                                    }
                                    if any_dirty {
                                        var lv = Vec[i64].with_capacity(w)
                                        k = 0
                                        while k < w {
                                            if dirty[lane + k] != 0 && cur_v[lane + k] >= 0 {
                                                lv.push(cur_v[lane + k])
                                            } else {
                                                let ld = mir_new_vreg(mut m, MT_F64)
                                                let _ = mir_emit_before(mut m, iid, MOP_LOAD, MT_F64, MW_F64, ld, pbase, -1, -1, (lane + k) * 8)
                                                lv.push(ld)
                                            }
                                            k += 1
                                        }
                                        let pv = if w == 4 {
                                            slp_emit_pack4_before(mut m, iid, lv[0], lv[1], lv[2], lv[3])
                                        } else {
                                            slp_emit_pack2_before(mut m, iid, lv[0], lv[1])
                                        }
                                        ic_to_copy(mut m, iid, pv)
                                        made_copy = true
                                    }
                                }
                            }
                            iid = nxt
                        }

                        // Flush final dirty lanes right before block terminator, matching `first_v4_off`
                        let term = m.bb_last[bb]
                        if first_v4_off >= 0 &&
                           dirty[first_v4_off] != 0 && dirty[first_v4_off + 1] != 0 &&
                           dirty[first_v4_off + 2] != 0 && dirty[first_v4_off + 3] != 0
                        {
                            // Try 4-wide SLP AXPY upgrade: `cur_v[voff+k] == ffma(scale, b_k, load [pbase+(voff+k)*8])`
                            var slp_ok = true
                            var scale_v: i64 = -1
                            var fma_iids = Vec[i64].with_capacity(4)
                            var b_vals = Vec[i64].with_capacity(4)
                            var b_iids = Vec[i64].with_capacity(4)
                            var bbase: i64 = -1
                            var all_b_loads = true

                            k = 0
                            while k < 4 {
                                let fv = cur_v[first_v4_off + k]
                                if fv < 0 || fv >= m.vreg_def.len() { slp_ok = false; break }
                                let fd = m.vreg_def[fv]
                                if fd < 0 || m.in_dead[fd] != 0 || m.in_bb[fd] != bb || m.in_op[fd] != MOP_FFMA || m.in_ty[fd] != MT_F64 {
                                    slp_ok = false; break
                                }
                                let fc = m.in_c[fd]
                                if fc < 0 || fc >= m.vreg_def.len() { slp_ok = false; break }
                                let fcd = m.vreg_def[fc]
                                if fcd < 0 || m.in_dead[fcd] != 0 || m.in_bb[fcd] != bb ||
                                   m.in_op[fcd] != MOP_LOAD || m.in_sub[fcd] != MW_F64 ||
                                   m.in_a[fcd] != pbase || m.in_imm[fcd] != (first_v4_off + k) * 8
                                {
                                    slp_ok = false; break
                                }
                                let fa = m.in_a[fd]
                                let fb = m.in_b[fd]
                                var bk: i64 = -1
                                if k == 0 {
                                    // Pick the loop-invariant / non-load operand as `scale_v`
                                    let fb_is_ld = fb >= 0 && fb < m.vreg_def.len() && m.vreg_def[fb] >= 0 &&
                                                   m.in_op[m.vreg_def[fb]] == MOP_LOAD && m.in_bb[m.vreg_def[fb]] == bb
                                    if fb_is_ld {
                                        scale_v = fa; bk = fb
                                    } else {
                                        scale_v = fb; bk = fa
                                    }
                                } else {
                                    if fa == scale_v { bk = fb }
                                    else if fb == scale_v { bk = fa }
                                    else { slp_ok = false; break }
                                }
                                fma_iids.push(fd)
                                b_vals.push(bk)
                                if bk >= 0 && bk < m.vreg_def.len() && m.vreg_def[bk] >= 0 {
                                    let bkd = m.vreg_def[bk]
                                    if m.in_dead[bkd] == 0 && m.in_bb[bkd] == bb &&
                                       m.in_op[bkd] == MOP_LOAD && m.in_sub[bkd] == MW_F64 &&
                                       m.in_imm[bkd] == (first_v4_off + k) * 8 && slp_is_fresh_alloc(m, m.in_a[bkd])
                                    {
                                        if k == 0 { bbase = m.in_a[bkd] }
                                        else if m.in_a[bkd] != bbase { all_b_loads = false }
                                        b_iids.push(bkd)
                                    } else {
                                        all_b_loads = false
                                    }
                                } else {
                                    all_b_loads = false
                                }
                                k += 1
                            }

                            // Verify the 4 FFMA destinations are not used anywhere else in the function
                            if slp_ok {
                                var check_r: i64 = 0
                                while check_r < n_rpo && slp_ok {
                                    var ci = m.bb_first[cfg.rpo[check_r]]
                                    while ci >= 0 && slp_ok {
                                        let cop = m.in_op[ci]
                                        let cmask = mir_op_vreg_mask(cop)
                                        var ck: i64 = 0
                                        while ck < 4 {
                                            let fv = cur_v[first_v4_off + ck]
                                            if ((cmask & 1) != 0 && m.in_a[ci] == fv) ||
                                               ((cmask & 2) != 0 && m.in_b[ci] == fv) ||
                                               ((cmask & 4) != 0 && m.in_c[ci] == fv)
                                            {
                                                slp_ok = false; break
                                            }
                                            if (cmask & 8) != 0 {
                                                let ast = m.in_aux_start[ci]
                                                let aln = m.in_aux_len[ci]
                                                var ak: i64 = 0
                                                while ak < aln {
                                                    let av = if cop == MOP_PHI { m.aux_b[ast + ak] } else { m.aux_a[ast + ak] }
                                                    if av == fv { slp_ok = false; break }
                                                    ak += 1
                                                }
                                            }
                                            ck += 1
                                        }
                                        ci = m.in_next[ci]
                                    }
                                    check_r += 1
                                }
                            }

                            if slp_ok {
                                // If `b_vals` are 4 scalar loads from `bbase` with no subsequent writes to `bbase`,
                                // hoist/sink them together right before `term` so peak XMM pressure is minimal,
                                // and coalesce a 32B `vstore.f64x4 [bbase + voff*8]` if `bbase` reads 32B there!
                                var b_no_later_writes = false
                                var b_needs_v4_wb = false
                                if all_b_loads && bbase >= 0 && bbase != pbase {
                                    b_no_later_writes = true
                                    var seen_b_load = false
                                    var b_has_v4_ld = false
                                    var b_had_scalar_st = false
                                    var scan = m.bb_first[bb]
                                    while scan >= 0 {
                                        let sop = m.in_op[scan]
                                        if scan == b_iids[0] || scan == b_iids[1] || scan == b_iids[2] || scan == b_iids[3] {
                                            seen_b_load = true
                                        } else if (sop == MOP_STORE || sop == MOP_VSTORE) && m.in_a[scan] == bbase {
                                            if seen_b_load { b_no_later_writes = false }
                                            if sop == MOP_STORE {
                                                let sl = m.in_imm[scan] >> 3
                                                if sl >= first_v4_off && sl < first_v4_off + 4 { b_had_scalar_st = true }
                                            }
                                        } else if sop == MOP_VLOAD && m.in_a[scan] == bbase &&
                                                  m.in_sub[scan] == VSUB_F64X4 && m.in_imm[scan] == first_v4_off * 8
                                        {
                                            b_has_v4_ld = true
                                        }
                                        scan = m.in_next[scan]
                                    }
                                    if b_no_later_writes && b_has_v4_ld && b_had_scalar_st {
                                        b_needs_v4_wb = true
                                    }
                                }

                                // Emit compact 4-wide vector AXPY right before `term`
                                if b_no_later_writes {
                                    // Sink fresh loads of `bbase` right next to `pack4` (keeps live range ~3 insts!)
                                    k = 0
                                    while k < 4 {
                                        let nld = mir_new_vreg(mut m, MT_F64)
                                        let _ = mir_emit_before(mut m, term, MOP_LOAD, MT_F64, MW_F64, nld, bbase, -1, -1, (first_v4_off + k) * 8)
                                        b_vals[k] = nld
                                        k += 1
                                    }
                                }
                                let vb = slp_emit_pack4_before(mut m, term, b_vals[0], b_vals[1], b_vals[2], b_vals[3])
                                if b_needs_v4_wb {
                                    let _ = mir_emit_before(mut m, term, MOP_VSTORE, MT_VOID, VSUB_F64X4, -1, bbase, vb, -1, first_v4_off * 8)
                                }
                                let va = mir_new_vreg(mut m, MT_V256)
                                let _ = mir_emit_before(mut m, term, MOP_VLOAD, MT_V256, VSUB_F64X4, va, pbase, -1, -1, first_v4_off * 8)
                                let vs = mir_new_vreg(mut m, MT_V256)
                                let _ = mir_emit_before(mut m, term, MOP_VSPLAT, MT_V256, VSUB_F64X4, vs, scale_v, -1, -1, 0)
                                let vr = mir_new_vreg(mut m, MT_V256)
                                let _ = mir_emit_before(mut m, term, MOP_VFMA, MT_V256, VSUB_F64X4, vr, vs, vb, va, 0)
                                let _ = mir_emit_before(mut m, term, MOP_VSTORE, MT_VOID, VSUB_F64X4, -1, pbase, vr, -1, first_v4_off * 8)
                                k = 0
                                while k < 4 {
                                    mir_remove_inst(mut m, fma_iids[k])
                                    k += 1
                                }
                                dirty[first_v4_off] = 0
                                dirty[first_v4_off + 1] = 0
                                dirty[first_v4_off + 2] = 0
                                dirty[first_v4_off + 3] = 0
                            } else {
                                let pv = slp_emit_pack4_before(
                                    mut m, term,
                                    cur_v[first_v4_off], cur_v[first_v4_off + 1],
                                    cur_v[first_v4_off + 2], cur_v[first_v4_off + 3],
                                )
                                let _ = mir_emit_before(mut m, term, MOP_VSTORE, MT_VOID, VSUB_F64X4, -1, pbase, pv, -1, first_v4_off * 8)
                                dirty[first_v4_off] = 0
                                dirty[first_v4_off + 1] = 0
                                dirty[first_v4_off + 2] = 0
                                dirty[first_v4_off + 3] = 0
                            }
                        }
                        if first_v2_off >= 0 && dirty[first_v2_off] != 0 && dirty[first_v2_off + 1] != 0 {
                            let pv = slp_emit_pack2_before(mut m, term, cur_v[first_v2_off], cur_v[first_v2_off + 1])
                            let _ = mir_emit_before(mut m, term, MOP_VSTORE, MT_VOID, VSUB_F64X2, -1, pbase, pv, -1, first_v2_off * 8)
                            dirty[first_v2_off] = 0
                            dirty[first_v2_off + 1] = 0
                        }
                        k = 0
                        while k < 8 {
                            if dirty[k] != 0 && cur_v[k] >= 0 {
                                let _ = mir_emit_before(mut m, term, MOP_STORE, MT_VOID, MW_F64, -1, pbase, cur_v[k], -1, k * 8)
                            }
                            k += 1
                        }
                        total_rewrites += 1
                    }
                    bi += 1
                }
            }
        }
        r += 1
    }

    if made_copy {
        let _ = opt_copy_prop(mut m, fid)
    }
    total_rewrites
}

// Splits live ranges of call-crossing loop-invariant values at the preheader of
// call-free loops (`v_local = copy v`). When a function has calls outside a hot
// call-free loop (e.g. `energy()` before/after a simulation loop), call-crossing
// pointers would otherwise be restricted to only 5 callee-saved GPRs and XMM
// values forced to spill, even though caller-saved GPRs and XMMs are free inside
// the loop.
fn is_split_call_op(op: i64) -> bool {
    op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT ||
    op == MOP_SYSCALL || op == MOP_TAILCALL || op == MOP_TAILCALL_IND ||
    op == MOP_FIBER_SWAP
}

fn opt_split_call_free_loop_ins_fast(
    mut m: MirMod,
    fid: i64,
    mut fcfg: MirFastCfg,
    mut sc: MirScratch,
    mut ctx: OptCtx
) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var total_splits: i64 = 0
    ctx.licm_hdrs.clear() // handled header BB IDs
    var pass: i64 = 0
    while pass < 8 {
        pass += 1
        mir_fcfg_ensure(m, fid, CFG_LOOPS, mut fcfg, mut sc)
        let n_rpo = fcfg.n_rpo
        if n_rpo <= 2 || !fcfg.has_loops { break }

        opt_vec_fill(mut sc.tmp2, n_rpo, 0) // rpo_has_call
        var fn_has_call = false
        var r: i64 = 0
        while r < n_rpo {
            var iid = m.bb_first[fcfg.rpo[r]]
            while iid >= 0 {
                if is_split_call_op(m.in_op[iid]) {
                    sc.tmp2[r] = 1
                    fn_has_call = true
                    break
                }
                iid = m.in_next[iid]
            }
            r += 1
        }
        if !fn_has_call { break }

        opt_vec_fill(mut sc.tmp3, n_rpo, 0) // covered
        opt_vec_fill(mut sc.tmp1, n_rpo, 0) // in_loop epoch
        var in_ep: i64 = 0
        var did_cfg_change = false
        var h: i64 = 1
        while h < n_rpo {
            let hbb = fcfg.rpo[h]
            if fcfg.is_loop_hdr[h] != 0 && sc.tmp3[h] == 0 {
                in_ep += 1
                ctx.licm_blocks.clear()
                ctx.licm_work.clear()
                sc.tmp1[h] = in_ep
                ctx.licm_blocks.push(h)
                let h_pre = fcfg.dom_pre[h]
                let h_end = fcfg.dom_end[h]
                let hps = fcfg.pred_start[h]
                let hpl = fcfg.pred_len[h]
                var pi: i64 = 0
                while pi < hpl {
                    let pr = fcfg.preds[hps + pi]
                    let p_pre = fcfg.dom_pre[pr]
                    if h_pre <= p_pre && p_pre < h_end && sc.tmp1[pr] != in_ep {
                        sc.tmp1[pr] = in_ep
                        ctx.licm_blocks.push(pr)
                        ctx.licm_work.push(pr)
                    }
                    pi += 1
                }
                while ctx.licm_work.len() > 0 {
                    let cur = ctx.licm_work.pop()
                    let ps = fcfg.pred_start[cur]
                    let pl = fcfg.pred_len[cur]
                    var k: i64 = 0
                    while k < pl {
                        let pr = fcfg.preds[ps + k]
                        if sc.tmp1[pr] != in_ep {
                            sc.tmp1[pr] = in_ep
                            ctx.licm_blocks.push(pr)
                            ctx.licm_work.push(pr)
                        }
                        k += 1
                    }
                }

                var loop_has_call = false
                var li: i64 = 0
                while li < ctx.licm_blocks.len() {
                    let lr = ctx.licm_blocks[li]
                    let l_pre = fcfg.dom_pre[lr]
                    if h_pre > l_pre || l_pre >= h_end || sc.tmp2[lr] != 0 {
                        loop_has_call = true
                        break
                    }
                    li += 1
                }
                if !loop_has_call {
                    li = 0
                    while li < ctx.licm_blocks.len() {
                        sc.tmp3[ctx.licm_blocks[li]] = 1
                        li += 1
                    }
                    var already = false
                    var hi: i64 = 0
                    while hi < ctx.licm_hdrs.len() {
                        if ctx.licm_hdrs[hi] == hbb { already = true; break }
                        hi += 1
                    }
                    if !already {
                        ctx.licm_hdrs.push(hbb)

                        let nvregs = m.vreg_ty.len()
                        let used_ep = mir_scratch_next_vr(mut sc, nvregs)
                        ctx.licm_hoist.clear() // used_list
                        li = 0
                        while li < ctx.licm_blocks.len() {
                            let lbb = fcfg.rpo[ctx.licm_blocks[li]]
                            var iid = m.bb_first[lbb]
                            while iid >= 0 {
                                let op = m.in_op[iid]
                                let mask = mir_op_vreg_mask(op)
                                if (mask & 1) != 0 {
                                    let v = m.in_a[iid]
                                    if v >= 0 && v < nvregs && sc.vr_epoch[v] != used_ep {
                                        sc.vr_epoch[v] = used_ep
                                        ctx.licm_hoist.push(v)
                                    }
                                }
                                if (mask & 2) != 0 {
                                    let v = m.in_b[iid]
                                    if v >= 0 && v < nvregs && sc.vr_epoch[v] != used_ep {
                                        sc.vr_epoch[v] = used_ep
                                        ctx.licm_hoist.push(v)
                                    }
                                }
                                if (mask & 4) != 0 {
                                    let v = m.in_c[iid]
                                    if v >= 0 && v < nvregs && sc.vr_epoch[v] != used_ep {
                                        sc.vr_epoch[v] = used_ep
                                        ctx.licm_hoist.push(v)
                                    }
                                }
                                if (mask & 8) != 0 {
                                    let ast = m.in_aux_start[iid]
                                    let aln = m.in_aux_len[iid]
                                    var ak: i64 = 0
                                    while ak < aln {
                                        let v = if op == MOP_PHI { m.aux_b[ast + ak] } else { m.aux_a[ast + ak] }
                                        if v >= 0 && v < nvregs && sc.vr_epoch[v] != used_ep {
                                            sc.vr_epoch[v] = used_ep
                                            ctx.licm_hoist.push(v)
                                        }
                                        ak += 1
                                    }
                                }
                                iid = m.in_next[iid]
                            }
                            li += 1
                        }

                        var cands = Vec[i64].with_capacity(16)
                        var gpr_cross: i64 = 0
                        var xmm_cross: i64 = 0
                        let rpo_ep = fcfg.rpo_epoch
                        let nbb = sc.bb_epoch.len()
                        var ui: i64 = 0
                        while ui < ctx.licm_hoist.len() {
                            let v = ctx.licm_hoist[ui]
                            if v >= 0 && v < m.vreg_def.len() {
                                let d = m.vreg_def[v]
                                if d >= 0 && m.in_dead[d] == 0 {
                                    let dop = m.in_op[d]
                                    if dop != MOP_CONST_I64 && !(dop == MOP_ALLOCA && m.in_sub[d] <= 16) {
                                        let dbb = m.in_bb[d]
                                        let dr = if dbb >= 0 && dbb < nbb && sc.bb_epoch[dbb] == rpo_ep { sc.bb_rpo[dbb] } else { -1 }
                                        if dr >= 0 && sc.tmp1[dr] != in_ep &&
                                           fcfg.dom_pre[dr] <= h_pre && h_pre < fcfg.dom_end[dr]
                                        {
                                            var crosses = false
                                            var scan = m.in_next[d]
                                            while scan >= 0 {
                                                if is_split_call_op(m.in_op[scan]) {
                                                    crosses = true
                                                    break
                                                }
                                                scan = m.in_next[scan]
                                            }
                                            if !crosses {
                                                var cur_r = fcfg.idom[h]
                                                while cur_r >= 0 && cur_r != dr {
                                                    if sc.tmp2[cur_r] != 0 {
                                                        crosses = true
                                                        break
                                                    }
                                                    cur_r = fcfg.idom[cur_r]
                                                }
                                            }
                                            if crosses {
                                                cands.push(v)
                                                let vty = m.vreg_ty[v]
                                                if vty == MT_F32 || vty == MT_F64 || vty == MT_V128 || vty == MT_V256 {
                                                    xmm_cross += 1
                                                } else {
                                                    gpr_cross += 1
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            ui += 1
                        }

                        if xmm_cross > 0 || gpr_cross > 4 {
                            let old_n_bbs = m.bb_first.len()
                            let pre_bb = flicm_ensure_preheader(mut m, fid, fcfg, h, sc.tmp1, in_ep)
                            if pre_bb >= 0 {
                                let pre_term = m.bb_last[pre_bb]
                                let repl_ep = mir_scratch_next_vr2(mut sc, m.vreg_ty.len())
                                var ci: i64 = 0
                                while ci < cands.len() {
                                    let v = cands[ci]
                                    let vty = m.vreg_ty[v]
                                    let is_xmm = vty == MT_F32 || vty == MT_F64 || vty == MT_V128 || vty == MT_V256
                                    if is_xmm || gpr_cross > 4 {
                                        let nv = mir_new_vreg(mut m, vty)
                                        let _ = mir_emit_before(mut m, pre_term, MOP_COPY, vty, 0, nv, v, -1, -1, 0)
                                        sc.vr2_epoch[v] = repl_ep
                                        sc.vr2_val[v] = nv
                                        total_splits += 1
                                    }
                                    ci += 1
                                }
                                let nvr2 = sc.vr2_epoch.len()
                                li = 0
                                while li < ctx.licm_blocks.len() {
                                    let lbb = fcfg.rpo[ctx.licm_blocks[li]]
                                    var iid = m.bb_first[lbb]
                                    while iid >= 0 {
                                        let op = m.in_op[iid]
                                        let mask = mir_op_vreg_mask(op)
                                        if (mask & 1) != 0 {
                                            let va = m.in_a[iid]
                                            if va >= 0 && va < nvr2 && sc.vr2_epoch[va] == repl_ep { m.in_a[iid] = sc.vr2_val[va] }
                                        }
                                        if (mask & 2) != 0 {
                                            let vb = m.in_b[iid]
                                            if vb >= 0 && vb < nvr2 && sc.vr2_epoch[vb] == repl_ep { m.in_b[iid] = sc.vr2_val[vb] }
                                        }
                                        if (mask & 4) != 0 {
                                            let vc = m.in_c[iid]
                                            if vc >= 0 && vc < nvr2 && sc.vr2_epoch[vc] == repl_ep { m.in_c[iid] = sc.vr2_val[vc] }
                                        }
                                        if (mask & 8) != 0 {
                                            let ast = m.in_aux_start[iid]
                                            let aln = m.in_aux_len[iid]
                                            var ak: i64 = 0
                                            while ak < aln {
                                                if op == MOP_PHI {
                                                    let ov = m.aux_b[ast + ak]
                                                    if ov >= 0 && ov < nvr2 && sc.vr2_epoch[ov] == repl_ep { m.aux_b[ast + ak] = sc.vr2_val[ov] }
                                                } else {
                                                    let ov = m.aux_a[ast + ak]
                                                    if ov >= 0 && ov < nvr2 && sc.vr2_epoch[ov] == repl_ep { m.aux_a[ast + ak] = sc.vr2_val[ov] }
                                                }
                                                ak += 1
                                            }
                                        }
                                        iid = m.in_next[iid]
                                    }
                                    li += 1
                                }
                                if m.bb_first.len() != old_n_bbs {
                                    mir_fcfg_invalidate(mut fcfg)
                                    did_cfg_change = true
                                    break
                                }
                            }
                        }
                    }
                }
            }
            h += 1
        }
        if !did_cfg_change { break }
    }
    total_splits
}

fn opt_split_call_free_loop_ins(mut m: MirMod, fid: i64) -> i64 {
    if fid < 0 || fid >= m.fn_entry_bb.len() || m.fn_entry_bb[fid] < 0 { return 0 }
    var sc = mir_scratch_new(m.bb_first.len(), m.vreg_ty.len())
    var fcfg = mir_fcfg_new()
    var ctx = opt_ctx_new(m, 64, 64)
    opt_split_call_free_loop_ins_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
}

// Loop-header precondition bitmask computed directly from cached `MirFastCfg`
const LH_TWO_PRED: i64    = 1
const LH_FULL_UNROLL: i64 = 2
const LH_LOOP_UNROLL: i64 = 4
const LH_REDUCE: i64      = 8
const LH_MOD_PUSH: i64    = 16
const LH_MOD_IV: i64      = 32

fn scan_loop_hdr_flags(m: MirMod, fcfg: MirFastCfg, sc: MirScratch, fs: i64) -> i64 {
    if !fcfg.has_loops || fcfg.n_rpo <= 2 { return 0 }
    var flags: i64 = 0
    var r: i64 = 1
    while r < fcfg.n_rpo {
        if fcfg.is_loop_hdr[r] != 0 && fcfg.pred_len[r] == 2 {
            flags = flags | LH_TWO_PRED
            let hdr = fcfg.rpo[r]
            let hterm = m.bb_last[hdr]
            if hterm >= 0 && m.in_op[hterm] == MOP_BR_ICMP {
                let hcc = m.in_sub[hterm]
                let rhs_const = mir_is_const_i64(m, m.in_b[hterm])
                if rhs_const && (fs & FS_REM) != 0 {
                    flags = flags | LH_MOD_IV
                }
                var n_phis: i64 = 0
                var only_2phis = true
                var only_phis_nops = true
                var hi = m.bb_first[hdr]
                while hi >= 0 && hi != hterm {
                    let op = m.in_op[hi]
                    if op == MOP_PHI {
                        n_phis += 1
                        if m.in_aux_len[hi] != 2 { only_2phis = false }
                    } else if op == MOP_NOP {
                        only_2phis = false
                    } else {
                        only_2phis = false
                        only_phis_nops = false
                        break
                    }
                    hi = m.in_next[hi]
                }
                if only_2phis && n_phis >= 1 && n_phis <= 8 {
                    if rhs_const && (hcc == CC_SLT || hcc == CC_SLE) {
                        flags = flags | LH_FULL_UNROLL
                    }
                    let tbb = mir_unpack_true_bb(m.in_imm[hterm])
                    let fbb = mir_unpack_false_bb(m.in_imm[hterm])
                    let tr = fcfg_bb_rpo(fcfg, sc, tbb)
                    let fr = fcfg_bb_rpo(fcfg, sc, fbb)
                    let t_single_body = tr > 0 && fcfg.pred_len[tr] == 1 && tbb != hdr &&
                        m.bb_last[tbb] >= 0 && m.in_op[m.bb_last[tbb]] == MOP_JMP && m.in_imm[m.bb_last[tbb]] == hdr
                    let f_single_body = fr > 0 && fcfg.pred_len[fr] == 1 && fbb != hdr &&
                        m.bb_last[fbb] >= 0 && m.in_op[m.bb_last[fbb]] == MOP_JMP && m.in_imm[m.bb_last[fbb]] == hdr
                    if n_phis <= 6 && (t_single_body || f_single_body) {
                        flags = flags | LH_LOOP_UNROLL
                    }
                    if n_phis == 2 && hcc == CC_SLT && t_single_body {
                        flags = flags | LH_REDUCE
                    }
                }
                if only_phis_nops && n_phis == 5 && hcc == CC_SLT && fcfg.n_rpo > 4 && (fs & FS_STORE_IDX) != 0 {
                    flags = flags | LH_MOD_PUSH
                }
            }
        }
        r += 1
    }
    flags
}

pub fn mir_optimize(mut m: MirMod, opt_level: i64) {
    let n_fns = m.fn_names.len()
    if n_fns == 0 { return }

    // Prune unreachable functions before any analysis or mem2reg
    let _ = opt_prune_dead_fns(mut m)

    var sc = mir_scratch_new(m.bb_first.len(), m.vreg_ty.len())
    var fcfg = mir_fcfg_new()
    var m2r_buf = mir_m2r_buf_new()

    // Stage 1: Pruned SSA construction (`mem2reg`) for every live function (zero per-fn allocs!)
    var fid: i64 = 0
    while fid < n_fns {
        if m.fn_entry_bb[fid] >= 0 {
            let _ = mir_mem2reg_fast(mut m, fid, mut fcfg, mut sc, mut m2r_buf, false)
            if (m.fn_flags[fid] & MF_HAS_HINTS) != 0 { lower_hints(mut m, fid, opt_level > 0) }
        }
        fid += 1
    }

    if opt_level <= 0 {
        opt_analyze_leaf_fast(mut m, mut fcfg, mut sc)
        return
    }

    var ctx = opt_ctx_new(m, 1024, 512)
    var live = Bytes.zeroed(m.in_op.len())
    var work = Vec[i64].with_capacity(64)

    if opt_level == 1 {
        fid = 0
        while fid < n_fns {
            if m.fn_entry_bb[fid] >= 0 {
                mir_fcfg_invalidate(mut fcfg)
                let _ = opt_copy_prop_fast(mut m, fid, mut sc)
                let _ = opt_sccp_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                let _ = opt_instcombine_fast(mut m, fid, mut fcfg, mut sc)
                let _ = dce_sweep(mut m, fid, ctx.op_mask, mut live, mut work)
                let _ = opt_cfg_simplify_fast(mut m, fid, mut fcfg, mut sc, false)
            }
            fid += 1
        }
        mir_refresh_loop_depths_fast(mut m, mut fcfg, mut sc, true)
        return
    }

    // opt_level >= 2: Full industrial SSA optimizing pipeline
    // Stage 2: Self tail-recursion, additive accumulator recursion, 1-level self-inlining,
    // AND inline loop-depth computation reusing `fcfg` for Stage 3 inlining!
    var stage2_cfg_changed = Bytes.zeroed(n_fns)
    var stage2_need_depth = Bytes.zeroed(n_fns)
    fid = 0
    while fid < n_fns {
        let entry = m.fn_entry_bb[fid]
        if entry >= 0 {
            mir_fcfg_invalidate(mut fcfg)
            let c_cfg = opt_cfg_simplify_fast(mut m, fid, mut fcfg, mut sc, true)
            if c_cfg > 0 { stage2_cfg_changed[fid] = 1 }
            let c_tco = opt_tco_to_loop(mut m, fid) + opt_accum_tco(mut m, fid)
            if c_tco > 0 {
                stage2_need_depth[fid] = 1
            } else if mir_bb_succ_count(m, entry) == 0 {
                m.bb_loop_depth[entry] = 0
            } else {
                mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
                if fcfg.has_retreating {
                    mir_fcfg_ensure(m, fid, CFG_LOOPS, mut fcfg, mut sc)
                    mir_fcfg_apply_loop_depths(mut m, fcfg)
                } else {
                    var dr: i64 = 0
                    while dr < fcfg.n_rpo {
                        m.bb_loop_depth[fcfg.rpo[dr]] = 0
                        dr += 1
                    }
                }
            }
        }
        fid += 1
    }
    let n_self_in = opt_self_inline(mut m)

    // Stage 3: Bounded function inlining (refresh loop depths ONLY for TCO/self-inlined fns!)
    if n_self_in > 0 {
        mir_refresh_loop_depths_fast(mut m, mut fcfg, mut sc, false)
    } else {
        fid = 0
        while fid < n_fns {
            if m.fn_entry_bb[fid] >= 0 && stage2_need_depth[fid] != 0 {
                mir_fcfg_invalidate(mut fcfg)
                mir_fcfg_ensure(m, fid, CFG_LOOPS, mut fcfg, mut sc)
                mir_fcfg_apply_loop_depths(mut m, fcfg)
            }
            fid += 1
        }
    }
    var inlined_into = Bytes.zeroed(n_fns)
    let n_inlined = opt_inline_fast(mut m, ctx.fn_kind, mut inlined_into)

    // Prune functions that became completely dead after inlining
    if n_inlined > 0 {
        let _ = opt_prune_dead_fns(mut m)
    }

    // Promote any newly non-escaping stack allocas ONLY in callers that received an inline
    // (or had dead blocks pruned in Stage 2)
    if n_inlined > 0 {
        fid = 0
        while fid < n_fns {
            if m.fn_entry_bb[fid] >= 0 && (inlined_into[fid] != 0 || stage2_cfg_changed[fid] != 0) {
                mir_fcfg_invalidate(mut fcfg)
                let _ = mir_mem2reg_fast(mut m, fid, mut fcfg, mut sc, mut m2r_buf, false)
            }
            fid += 1
        }
    }

    // Stage 4: Two rounds of core SSA scalar/loop/vector/CFG optimizations with
    // shared MirFastCfg, reusable scratch, per-function summary flags, and exact
    // idempotence tracking across rounds (`last_chg_stage`)!
    var last_chg_stage = Bytes.zeroed(n_fns)
    var fn_dirty_ic = Bytes.zeroed(n_fns)
    var fn_dirty_dce = Bytes.zeroed(n_fns)
    var round: i64 = 0
    while round < 2 {
        opt_ctx_reset_ro(mut ctx)
        fid = 0
        while fid < n_fns {
            let ls = last_chg_stage[fid]
            if m.fn_entry_bb[fid] >= 0 && (round == 0 || ls >= 2) {
                mir_fcfg_invalidate(mut fcfg)
                var fs = fn_scan_summary(m, fid, ctx.fn_kind)

                let c_sccp = opt_sccp_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                let c_ic1 = opt_instcombine_fast(mut m, fid, mut fcfg, mut sc)
                if c_ic1 > 0 { fs = fs | FS_MUL | FS_STORE_IDX | FS_SELECT_CMP }

                var r_last: i64 = 0
                if c_sccp > 0 { r_last = 1 }
                if c_ic1 > 0 { r_last = 2 }
                var r1_chg = c_sccp + c_ic1

                var c_dom1: i64 = 0
                if (fs & FS_COND_BR) != 0 && (round == 0 || r1_chg > 0 || ls == 7 || ls >= 14) {
                    c_dom1 = opt_dom_simplify_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                    if c_dom1 > 0 { r_last = 3; r1_chg += c_dom1 }
                }
                var c_af1: i64 = 0
                if (fs & FS_MEM) != 0 && (round == 0 || r1_chg > 0 || ls == 6 || ls >= 13) {
                    c_af1 = opt_alloca_fwd_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                    if c_af1 > 0 { r_last = 4; r1_chg += c_af1 }
                }

                var real_after_sccp = c_ic1 + c_dom1 + c_af1
                var dirty_since_af = false
                var dirty_since_dom = c_af1 > 0
                var licm1_ran = false
                var dirty_since_licm1 = false
                var dirty_since_dce1 = round == 0 || r1_chg > 0

                if round == 0 {
                    var c_licm1: i64 = 0
                    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
                    if fcfg.has_retreating {
                        c_licm1 = opt_licm_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                        licm1_ran = true
                    }
                    if c_licm1 > 0 {
                        r_last = 5
                        real_after_sccp += c_licm1
                        dirty_since_af = true
                        dirty_since_dom = true
                    }
                    var c_af2: i64 = 0
                    if (fs & FS_MEM) != 0 && (dirty_since_af || c_af1 > 0) {
                        c_af2 = opt_alloca_fwd_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                        dirty_since_af = c_af2 > 0
                        if c_af2 > 0 { r_last = 6; real_after_sccp += c_af2; dirty_since_dom = true }
                    }
                    var c_dom2: i64 = 0
                    if (fs & FS_COND_BR) != 0 && dirty_since_dom {
                        c_dom2 = opt_dom_simplify_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                        dirty_since_dom = false
                        if c_dom2 > 0 { r_last = 7; real_after_sccp += c_dom2; dirty_since_af = true }
                    }
                    let _ = dce_sweep(mut m, fid, ctx.op_mask, mut live, mut work)
                    dirty_since_dce1 = false
                    var c_cfg1: i64 = 0
                    if inlined_into[fid] != 0 || c_sccp > 0 || c_ic1 > 0 || c_dom1 > 0 || c_dom2 > 0 || c_licm1 > 0 {
                        c_cfg1 = opt_cfg_simplify_fast(mut m, fid, mut fcfg, mut sc, false)
                        if c_cfg1 > 0 { r_last = 8; real_after_sccp += c_cfg1 }
                    }

                    var c_loop_xform: i64 = 0
                    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
                    if fcfg.has_retreating && fcfg.n_rpo > 2 {
                        mir_fcfg_ensure(m, fid, CFG_LOOPS, mut fcfg, mut sc)
                        if fcfg.has_loops {
                            let lh = scan_loop_hdr_flags(m, fcfg, sc, fs)
                            if (lh & LH_TWO_PRED) != 0 {
                                if fcfg.n_rpo > 4 && (fs & FS_VEC_GROW) != 0 {
                                    let c_vp = opt_vec_push_promote(mut m, fid)
                                    if c_vp > 0 {
                                        c_loop_xform += c_vp
                                        mir_fcfg_invalidate(mut fcfg)
                                        fs = fn_scan_summary(m, fid, ctx.fn_kind)
                                    }
                                }
                                if (fs & FS_MUL) != 0 {
                                    let c_iv = opt_iv_sr(mut m, fid)
                                    if c_iv > 0 {
                                        c_loop_xform += c_iv
                                        mir_fcfg_invalidate(mut fcfg)
                                    }
                                }
                                if (lh & LH_MOD_IV) != 0 {
                                    let c_miv = opt_mod_iv_sr(mut m, fid)
                                    if c_miv > 0 {
                                        c_loop_xform += c_miv
                                        mir_fcfg_invalidate(mut fcfg)
                                        fs = fn_scan_summary(m, fid, ctx.fn_kind)
                                    }
                                }
                            }
                        }
                    }
                    var c_div: i64 = 0
                    if (fs & (FS_SDIV | FS_REM)) != 0 {
                        c_div = opt_lower_const_div_fast(mut m, fid, mut fcfg, mut sc)
                        if c_div > 0 { fs = fs | FS_MUL }
                    }
                    if c_loop_xform + c_div > 0 { r_last = 9 }
                    real_after_sccp += c_loop_xform + c_div
                    var c_ic2: i64 = 0
                    if real_after_sccp > 0 || c_sccp > 0 {
                        c_ic2 = opt_instcombine_fast(mut m, fid, mut fcfg, mut sc)
                        if c_ic2 > 0 {
                            r_last = 9
                            real_after_sccp += c_ic2
                            fs = fs | FS_MUL | FS_STORE_IDX | FS_SELECT_CMP
                        }
                    }
                    let tail_r0 = c_cfg1 + c_loop_xform + c_div + c_ic2
                    if tail_r0 > 0 {
                        dirty_since_af = true
                        dirty_since_dom = true
                        dirty_since_licm1 = true
                        dirty_since_dce1 = true
                    }
                }

                // In Round 1, if nothing changed since the corresponding pass ran at the end of
                // Round 0 and returned 0, skip provably idempotent passes!
                var c_ifc: i64 = 0
                if (fs & FS_COND_BR) != 0 && (round == 0 || r1_chg > 0 || ls >= 11) {
                    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
                    if fcfg.n_rpo > 2 {
                        c_ifc = opt_if_convert_fast(mut m, fid, mut fcfg, mut sc)
                        if c_ifc > 0 { r_last = 10; r1_chg += c_ifc }
                    }
                }
                var c_gvn: i64 = 0
                if round == 0 || r1_chg > 0 || ls >= 12 {
                    c_gvn = opt_gvn_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                    if c_gvn > 0 { r_last = 11; r1_chg += c_gvn }
                }
                var c_licm2: i64 = 0
                if round == 0 || r1_chg > 0 || ls >= 13 {
                    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
                    if fcfg.has_retreating && (!licm1_ran || dirty_since_licm1 || c_ifc > 0 || c_gvn > 0) {
                        c_licm2 = opt_licm_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                        if c_licm2 > 0 { r_last = 12; r1_chg += c_licm2 }
                    }
                }
                let mid_chg = c_ifc + c_gvn + c_licm2
                real_after_sccp += mid_chg

                var c_af3: i64 = 0
                if (fs & FS_MEM) != 0 &&
                   ((round == 0 && (dirty_since_af || mid_chg > 0)) ||
                    (round == 1 && (c_af1 > 0 || mid_chg > 0)))
                {
                    c_af3 = opt_alloca_fwd_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                    if c_af3 > 0 { r_last = 13; r1_chg += c_af3; real_after_sccp += c_af3 }
                }
                var c_dom3: i64 = 0
                if (fs & FS_COND_BR) != 0 && (dirty_since_dom || mid_chg > 0 || c_af3 > 0) {
                    c_dom3 = opt_dom_simplify_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                    if c_dom3 > 0 { r_last = 14; r1_chg += c_dom3; real_after_sccp += c_dom3 }
                }
                var c_cp: i64 = 0
                if (round == 0 && (real_after_sccp > 0 || c_sccp > 0)) || (round == 1 && r1_chg > 0) {
                    c_cp = opt_copy_prop_fast(mut m, fid, mut sc)
                    if c_cp > 0 { r_last = 15; r1_chg += c_cp; real_after_sccp += c_cp }
                }
                var c_dce2: i64 = 0
                if dirty_since_dce1 || mid_chg > 0 || c_af3 > 0 || c_dom3 > 0 || c_cp > 0 {
                    c_dce2 = dce_sweep(mut m, fid, ctx.op_mask, mut live, mut work)
                    if c_dce2 > 0 && r_last < 11 { r_last = 11 }
                }
                var c_cfg2: i64 = 0
                if (round == 1 && r1_chg > 0) ||
                   (round == 0 && (dirty_since_dom || c_ifc > 0 || c_licm2 > 0 || c_dom3 > 0 || c_cp > 0))
                {
                    c_cfg2 = opt_cfg_simplify_fast(mut m, fid, mut fcfg, mut sc, false)
                    if c_cfg2 > 0 { r_last = 16; r1_chg += c_cfg2; real_after_sccp += c_cfg2 }
                }

                if opt_level >= 3 && (round == 0 || r1_chg > 0 || ls >= 17) {
                    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
                    if fcfg.has_retreating && fcfg.n_rpo > 2 {
                        mir_fcfg_ensure(m, fid, CFG_LOOPS, mut fcfg, mut sc)
                        if fcfg.has_loops {
                            var lh = scan_loop_hdr_flags(m, fcfg, sc, fs)
                            var uchg0: i64 = 0
                            if (lh & LH_FULL_UNROLL) != 0 {
                                uchg0 = opt_full_unroll_small(mut m, fid, 2, true)
                                if uchg0 > 0 {
                                    mir_fcfg_invalidate(mut fcfg)
                                    fs = fn_scan_summary(m, fid, ctx.fn_kind)
                                    mir_fcfg_ensure(m, fid, CFG_LOOPS, mut fcfg, mut sc)
                                    lh = scan_loop_hdr_flags(m, fcfg, sc, fs)
                                }
                            }
                            var vchg: i64 = 0
                            if round == 0 {
                                if (lh & LH_REDUCE) != 0 {
                                    let cr = opt_autovec_reduce(mut m, fid)
                                    if cr > 0 { vchg += cr; mir_fcfg_invalidate(mut fcfg) }
                                }
                                if (lh & LH_MOD_PUSH) != 0 {
                                    let cm = opt_autovec_mod_push(mut m, fid)
                                    if cm > 0 { vchg += cm; mir_fcfg_invalidate(mut fcfg) }
                                }
                                if (lh & LH_TWO_PRED) != 0 && (fs & FS_FLOAT) != 0 {
                                    let ca = opt_autovec_axpy(mut m, fid)
                                    if ca > 0 { vchg += ca; mir_fcfg_invalidate(mut fcfg) }
                                    let cf = opt_autovec_f64_loop(mut m, fid)
                                    if cf > 0 { vchg += cf; mir_fcfg_invalidate(mut fcfg) }
                                }
                            } else {
                                if (lh & LH_TWO_PRED) != 0 && (fs & FS_FLOAT) != 0 {
                                    let cf = opt_autovec_f64_loop(mut m, fid)
                                    if cf > 0 { vchg += cf; mir_fcfg_invalidate(mut fcfg) }
                                }
                            }
                            if vchg > 0 {
                                let _ = opt_sccp_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                                let _ = opt_cfg_simplify_fast(mut m, fid, mut fcfg, mut sc, false)
                                fs = fn_scan_summary(m, fid, ctx.fn_kind)
                                mir_fcfg_ensure(m, fid, CFG_LOOPS, mut fcfg, mut sc)
                                lh = scan_loop_hdr_flags(m, fcfg, sc, fs)
                            }
                            var uchg1: i64 = 0
                            if (lh & LH_FULL_UNROLL) != 0 {
                                let cu = opt_full_unroll_small(mut m, fid, 8, false)
                                if cu > 0 { uchg1 += cu; mir_fcfg_invalidate(mut fcfg) }
                            }
                            if round == 0 && (lh & LH_LOOP_UNROLL) != 0 {
                                let cu = opt_loop_unroll(mut m, fid)
                                if cu > 0 { uchg1 += cu; mir_fcfg_invalidate(mut fcfg) }
                            }
                            if uchg0 > 0 || vchg > 0 || uchg1 > 0 {
                                r_last = 17
                                r1_chg += uchg0 + vchg + uchg1
                                real_after_sccp += uchg0 + vchg + uchg1
                                mir_fcfg_invalidate(mut fcfg)
                                let _ = opt_sccp_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                                let _ = opt_instcombine_fast(mut m, fid, mut fcfg, mut sc)
                                let _ = opt_alloca_fwd_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                                let _ = opt_gvn_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                                let _ = opt_licm_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                                let _ = dce_sweep(mut m, fid, ctx.op_mask, mut live, mut work)
                                let _ = opt_cfg_simplify_fast(mut m, fid, mut fcfg, mut sc, false)
                            }
                        }
                    }
                }

                if round == 0 {
                    last_chg_stage[fid] = r_last
                    if r_last >= 10 { fn_dirty_ic[fid] = 1 }
                    if c_cfg2 > 0 { fn_dirty_dce[fid] = 1 }
                } else {
                    if r1_chg > 0 {
                        fn_dirty_ic[fid] = 1
                        if c_cfg2 > 0 { fn_dirty_dce[fid] = 1 }
                    } else if ls < 10 {
                        fn_dirty_ic[fid] = 0
                    }
                }
            }
            fid += 1
        }
        round += 1
    }

    // Prune any functions whose call sites were folded away during Stage 4
    let _ = opt_prune_dead_fns(mut m)

    // Stage 5 + Stage 6 merged: Final combining, FMA contraction, SLP/SROA, clean DCE,
    // cmp sinking, call-free loop splitting, loop-depth refresh & exact `MF_LEAF` in ONE pass!
    fid = 0
    while fid < n_fns {
        let entry = m.fn_entry_bb[fid]
        if entry >= 0 {
            mir_fcfg_invalidate(mut fcfg)
            let fs = fn_scan_summary(m, fid, ctx.fn_kind)
            var s5_changed: i64 = 0
            if fn_dirty_ic[fid] != 0 {
                s5_changed += opt_instcombine_fast(mut m, fid, mut fcfg, mut sc)
            }
            if opt_level >= 3 {
                if (fs & FS_FMA_CAND) != 0 {
                    s5_changed += opt_fuse_fma(mut m, fid)
                }
                if (fs & FS_FDIV_SQRT) != 0 {
                    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
                    if fcfg.has_retreating && opt_slp_f64_pair(mut m, fid) > 0 {
                        s5_changed += 1
                        mir_fcfg_invalidate(mut fcfg)
                        let _ = opt_gvn_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                        let _ = opt_licm_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                    }
                }
                if (fs & FS_VLOAD_F64X4) != 0 {
                    mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
                    if fcfg.has_retreating && opt_vec_buf_sroa(mut m, fid) > 0 {
                        s5_changed += 1
                        mir_fcfg_invalidate(mut fcfg)
                        let _ = opt_gvn_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                        let _ = opt_licm_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                    }
                }
            }
            if s5_changed > 0 || fn_dirty_dce[fid] != 0 {
                let _ = dce_sweep(mut m, fid, ctx.op_mask, mut live, mut work)
            }
            if (fs & FS_SELECT_CMP) != 0 {
                let _ = opt_sink_cmp_for_select_fast(mut m, fid, mut fcfg, mut sc)
            }
            if opt_level >= 2 && (fs & FS_CALL) != 0 {
                mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
                if fcfg.has_retreating && fcfg.n_rpo > 2 {
                    let _ = opt_split_call_free_loop_ins_fast(mut m, fid, mut fcfg, mut sc, mut ctx)
                }
            }

            // Stage 6 merged: refresh loop depths & compute exact `MF_LEAF` reusing `fcfg` and `fs`!
            let term0 = m.bb_last[entry]
            let top0 = if term0 >= 0 { m.in_op[term0] } else { -1 }
            if top0 != MOP_JMP && top0 != MOP_BR && top0 != MOP_BR_ICMP {
                m.bb_loop_depth[entry] = 0
                if s5_changed == 0 {
                    if (fs & FS_NON_LEAF) == 0 { m.fn_flags[fid] = m.fn_flags[fid] | MF_LEAF }
                    else { m.fn_flags[fid] = m.fn_flags[fid] & (MF_LEAF ^ -1) }
                } else {
                    var is_leaf = true
                    var iid = m.bb_first[entry]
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
                    if is_leaf { m.fn_flags[fid] = m.fn_flags[fid] | MF_LEAF }
                    else { m.fn_flags[fid] = m.fn_flags[fid] & (MF_LEAF ^ -1) }
                }
            } else {
                mir_fcfg_ensure(m, fid, CFG_EDGES, mut fcfg, mut sc)
                if fcfg.has_retreating {
                    mir_fcfg_ensure(m, fid, CFG_LOOPS, mut fcfg, mut sc)
                    mir_fcfg_apply_loop_depths(mut m, fcfg)
                } else {
                    var r: i64 = 0
                    while r < fcfg.n_rpo {
                        m.bb_loop_depth[fcfg.rpo[r]] = 0
                        r += 1
                    }
                }
                if s5_changed == 0 {
                    if (fs & FS_NON_LEAF) == 0 { m.fn_flags[fid] = m.fn_flags[fid] | MF_LEAF }
                    else { m.fn_flags[fid] = m.fn_flags[fid] & (MF_LEAF ^ -1) }
                } else {
                    var is_leaf = true
                    var r: i64 = 0
                    while r < fcfg.n_rpo && is_leaf {
                        var iid = m.bb_first[fcfg.rpo[r]]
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
                        r += 1
                    }
                    if is_leaf { m.fn_flags[fid] = m.fn_flags[fid] | MF_LEAF }
                    else { m.fn_flags[fid] = m.fn_flags[fid] & (MF_LEAF ^ -1) }
                }
            }
        }
        fid += 1
    }
}
