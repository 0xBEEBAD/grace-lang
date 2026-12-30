// compiler/checker.grace — High-Speed Symbol-Driven Semantic Checker,
// Borrow/Provenance/Effect/Must Verifier, Compile-Time Regex/SQL/HTML Validator,
// and Zero-Allocation Octagon/DBM Bounds & Div0 Prover.

use std.str
use std.collections.{HashMap}
use compiler.ast.*
use compiler.view_dsl.*

// ---------------------------------------------------------------------------
// Global Checker Symbol Tables (Integer-Keyed, Zero String Allocations!)
// ---------------------------------------------------------------------------
static mut g_chk_inited: i64 = 0

static mut g_eff_map: HashMap    = 0 // eff_sym -> 1
static mut g_global_mut: HashMap = 0 // (mid << 32) | sym -> 1 (const/static) | 2 (static mut)
static mut g_global_ty: HashMap  = 0 // (mid << 32) | sym -> TY_*
static mut g_impl_fn: HashMap    = 0 // (mid << 32) | sym_concat_dot(target, method) -> fn_node

// Static checker type tags
const TY_ANY: i64   = 0
const TY_INT: i64   = 1
const TY_FLOAT: i64 = 2
const TY_BOOL: i64  = 3
const TY_STR: i64   = 4
const TY_FN: i64    = 5
const TY_NAMED: i64 = 6
const TY_SIMD: i64  = 7

// Per-function local variable stack — 100% flat integer `Vec`s + O(1) `g_sym_to_loc[sym]`!
static mut g_sym_to_loc: Vec    = 0 // sym_id -> top slot index in g_loc_* (-1 if unbound)
static mut g_loc_sym: Vec       = 0 // local variable SymId
static mut g_loc_prev: Vec      = 0 // previous shadowed slot index for g_loc_sym[i]
static mut g_loc_flags: Vec     = 0
static mut g_loc_prov: Vec      = 0 // provenance root SymId (0 if none)
static mut g_loc_borrow: Vec    = 0 // borrow projection(s): 0=none, >0=SymId, <0=-(pool_idx+1)
static mut g_loc_decl_end: Vec  = 0
static mut g_loc_last_use: Vec  = 0
static mut g_loc_lt_len: Vec    = 0 // DBM `< len(v)`: 0=none, >0=vec SymId, <0=-(pool_idx+1) for "a|b"
static mut g_loc_headroom: Vec  = 0
static mut g_loc_len_of: Vec    = 0 // DBM `== v.len()`: 0=none, >0=vec SymId, <0=-(pool_idx+1)
static mut g_loc_const: Vec     = 0
static mut g_loc_ty: Vec        = 0
static mut g_loc_tname: Vec     = 0 // named type SymId (0 if none)
static mut g_loc_velem: Vec     = 0 // Vec element TY_* (TY_ANY if unresolved / non-Vec)
static mut g_loc_stmt_id: Vec   = 0 // NK_STMT_LET/VAR node for bare Vec.new() (-1 otherwise)
static mut g_chk_fn_has_velem: i64 = 0

// Overflow string pool for multi-vec DBM lists ("a|b") & multi-proj borrows ("p.x,q.y")
static mut g_chk_str_pool: StrVec = 0

// Reusable DBM snapshot stack for `if` / `while` / `&&` (zero heap alloc per branch!)
static mut g_snap_fl: Vec = 0
static mut g_snap_lt: Vec = 0
static mut g_snap_hr: Vec = 0
static mut g_snap_lo: Vec = 0
static mut g_call_mproj_stk: Vec = 0

const LF_MUT: i64       = 1
const LF_MOVED: i64     = 2
const LF_REF: i64       = 4
const LF_PARAM: i64     = 8
const LF_NONNEG: i64    = 16
const LF_NONZERO: i64   = 32
const LF_POS: i64       = 64
const LF_HAS_CONST: i64 = 128
const LF_DBM_MASK: i64  = 240 // LF_NONNEG | LF_NONZERO | LF_POS | LF_HAS_CONST

// 3-valued static precondition verdict
const REQ_VIOLATED: i64 = -1
const REQ_UNKNOWN: i64  = 0
const REQ_PROVED: i64   = 1
static mut g_chk_ce_ok: i64 = 0

// Current function context
static mut g_cur_mod: i64 = 0
static mut g_cur_fn_body: i64 = -1
static mut g_cur_fn_is_main_or_test: i64 = 0
static mut g_cur_fn_ret_is_ref: i64 = 0
static mut g_cur_fn_ret_ty: i64 = 0
static mut g_cur_fn_effs: Vec = 0      // SymIds
static mut g_active_with_effs: Vec = 0 // SymIds
static mut g_loop_starts: Vec = 0
static mut g_active_ref_count: i64 = 0
static mut g_chk_fn_count: i64 = 0
static mut g_chk_cl_hint_p0: i64 = 0
static mut g_chk_cl_hint_p1: i64 = 0
static mut g_chk_cl_hint_tn0: i64 = 0 // SymId
static mut g_chk_last_tn: i64 = 0     // auxiliary return channel for check_expr() -> tname SymId
static mut g_chk_mod_std_str: i64 = -2
static mut g_chk_mod_std_ui: i64 = -1

// Additional checker-specific well-known SymIds (cached once per process)
static mut g_chk_syms_inited: i64 = 0
static mut CS_FS_READ: i64 = 0
static mut CS_FS_WRITE: i64 = 0
static mut CS_CLOCK: i64 = 0
static mut CS_NET_HTTP: i64 = 0
static mut CS_FS_READ_TEXT: i64 = 0
static mut CS_FS_READ_BYTES: i64 = 0
static mut CS_FS_WRITE_TEXT: i64 = 0
static mut CS_FS_WRITE_BYTES: i64 = 0
static mut CS_CLOCK_NOW: i64 = 0
static mut CS_NET_GET: i64 = 0
static mut CS_NET_POST: i64 = 0
static mut CS_READ_U16_LE: i64 = 0
static mut CS_READ_U16_BE: i64 = 0
static mut CS_WRITE_U16_LE: i64 = 0
static mut CS_READ_U32_LE: i64 = 0
static mut CS_READ_U32_BE: i64 = 0
static mut CS_READ_I32_LE: i64 = 0
static mut CS_WRITE_U32_LE: i64 = 0
static mut CS_WRITE_F32_LE: i64 = 0
static mut CS_READ_U64_LE: i64 = 0
static mut CS_READ_U64_BE: i64 = 0
static mut CS_READ_I64_LE: i64 = 0
static mut CS_WRITE_U64_LE: i64 = 0
static mut CS_WRITE_F64_LE: i64 = 0
static mut CS_ANY: i64 = 0
static mut CS_ALL_L: i64 = 0
static mut CS_NONE: i64 = 0
static mut CS_BITMASK: i64 = 0
static mut CS_MOVEMASK: i64 = 0
static mut CS_COUNT_ONES: i64 = 0
static mut CS_FIRST_SET: i64 = 0
static mut CS_DOT_I8: i64 = 0
static mut CS_DOT_U8_I8: i64 = 0
static mut CS_SUM_I8: i64 = 0
static mut CS_DOT_I8_VEC: i64 = 0
static mut CS_DOT_U8_I8_VEC: i64 = 0
static mut CS_DOT_I8_VEC16: i64 = 0
static mut CS_DOT_U8_I8_VEC16: i64 = 0
static mut CS_REDUCE_ADD: i64 = 0
static mut CS_REDUCE_MIN: i64 = 0
static mut CS_REDUCE_MAX: i64 = 0
static mut CS_LANE: i64 = 0
static mut CS_TO_F32X8: i64 = 0
static mut CS_TO_F32X16: i64 = 0
static mut CS_TO_I32X8: i64 = 0
static mut CS_TO_I32X16: i64 = 0
static mut CS_AS_F32X8: i64 = 0
static mut CS_AS_F32X16: i64 = 0
static mut CS_AS_I32X4: i64 = 0
static mut CS_AS_U8X16: i64 = 0
static mut CS_AS_I32X8: i64 = 0
static mut CS_AS_U8X32: i64 = 0
static mut CS_CONCAT: i64 = 0
static mut CS_WINDOW_L: i64 = 0
static mut CS_ROUTER_L: i64 = 0

// RouteCtx & Router method return-type maps (SymId -> TY_*)
static mut g_rctx_mth_ty: HashMap = 0
static mut g_rtr_mth_ty: HashMap  = 0

fn chk_init_syms() {
    if g_chk_syms_inited == 1 { return }
    CS_FS_READ = sym_intern_str("fs.Read")
    CS_FS_WRITE = sym_intern_str("fs.Write")
    CS_CLOCK = sym_intern_str("Clock")
    CS_NET_HTTP = sym_intern_str("net.Http")
    CS_FS_READ_TEXT = sym_intern_str("read_text")
    CS_FS_READ_BYTES = sym_intern_str("read_bytes")
    CS_FS_WRITE_TEXT = sym_intern_str("write_text")
    CS_FS_WRITE_BYTES = sym_intern_str("write_bytes")
    CS_CLOCK_NOW = sym_intern_str("now")
    CS_NET_GET = sym_intern_str("get")
    CS_NET_POST = sym_intern_str("post")
    CS_READ_U16_LE = sym_intern_str("read_u16_le")
    CS_READ_U16_BE = sym_intern_str("read_u16_be")
    CS_WRITE_U16_LE = sym_intern_str("write_u16_le")
    CS_READ_U32_LE = sym_intern_str("read_u32_le")
    CS_READ_U32_BE = sym_intern_str("read_u32_be")
    CS_READ_I32_LE = sym_intern_str("read_i32_le")
    CS_WRITE_U32_LE = sym_intern_str("write_u32_le")
    CS_WRITE_F32_LE = sym_intern_str("write_f32_le")
    CS_READ_U64_LE = sym_intern_str("read_u64_le")
    CS_READ_U64_BE = sym_intern_str("read_u64_be")
    CS_READ_I64_LE = sym_intern_str("read_i64_le")
    CS_WRITE_U64_LE = sym_intern_str("write_u64_le")
    CS_WRITE_F64_LE = sym_intern_str("write_f64_le")
    CS_ANY = sym_intern_str("any")
    CS_ALL_L = sym_intern_str("all")
    CS_NONE = sym_intern_str("none")
    CS_BITMASK = sym_intern_str("bitmask")
    CS_MOVEMASK = sym_intern_str("movemask")
    CS_COUNT_ONES = sym_intern_str("count_ones")
    CS_FIRST_SET = sym_intern_str("first_set")
    CS_DOT_I8 = sym_intern_str("dot_i8")
    CS_DOT_U8_I8 = sym_intern_str("dot_u8_i8")
    CS_SUM_I8 = sym_intern_str("sum_i8")
    CS_DOT_I8_VEC = sym_intern_str("dot_i8_vec")
    CS_DOT_U8_I8_VEC = sym_intern_str("dot_u8_i8_vec")
    CS_DOT_I8_VEC16 = sym_intern_str("dot_i8_vec16")
    CS_DOT_U8_I8_VEC16 = sym_intern_str("dot_u8_i8_vec16")
    CS_REDUCE_ADD = sym_intern_str("reduce_add")
    CS_REDUCE_MIN = sym_intern_str("reduce_min")
    CS_REDUCE_MAX = sym_intern_str("reduce_max")
    CS_LANE = sym_intern_str("lane")
    CS_TO_F32X8 = sym_intern_str("to_f32x8")
    CS_TO_F32X16 = sym_intern_str("to_f32x16")
    CS_TO_I32X8 = sym_intern_str("to_i32x8")
    CS_TO_I32X16 = sym_intern_str("to_i32x16")
    CS_AS_F32X8 = sym_intern_str("as_f32x8")
    CS_AS_F32X16 = sym_intern_str("as_f32x16")
    CS_AS_I32X4 = sym_intern_str("as_i32x4")
    CS_AS_U8X16 = sym_intern_str("as_u8x16")
    CS_AS_I32X8 = sym_intern_str("as_i32x8")
    CS_AS_U8X32 = sym_intern_str("as_u8x32")
    CS_CONCAT = sym_intern_str("concat")
    CS_WINDOW_L = sym_intern_str("window")
    CS_ROUTER_L = sym_intern_str("router")

    g_rctx_mth_ty = HashMap.with_capacity(64)
    g_rctx_mth_ty.insert(sym_intern_str("param_i64"), TY_INT)
    g_rctx_mth_ty.insert(sym_intern_str("search_i64"), TY_INT)
    g_rctx_mth_ty.insert(sym_intern_str("tab_count"), TY_INT)
    g_rctx_mth_ty.insert(sym_intern_str("stack_depth"), TY_INT)
    g_rctx_mth_ty.insert(sym_intern_str("param_f64"), TY_FLOAT)
    g_rctx_mth_ty.insert(sym_intern_str("param_bool"), TY_BOOL)
    g_rctx_mth_ty.insert(sym_intern_str("search_bool"), TY_BOOL)
    g_rctx_mth_ty.insert(sym_intern_str("is_pending"), TY_BOOL)
    g_rctx_mth_ty.insert(sym_intern_str("is_ssr"), TY_BOOL)
    g_rctx_mth_ty.insert(sym_intern_str("can_pop"), TY_BOOL)
    g_rctx_mth_ty.insert(sym_intern_str("is_modal"), TY_BOOL)
    g_rctx_mth_ty.insert(sym_intern_str("path"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("full_path"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("param"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("search"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("search_or"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("hash"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("data"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("error"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("active_tab"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("tab_id"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("tab_label"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("tab_icon"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("tab_href"), TY_STR)
    g_rctx_mth_ty.insert(sym_intern_str("presentation"), TY_STR)

    g_rtr_mth_ty = HashMap.with_capacity(32)
    g_rtr_mth_ty.insert(sym_intern_str("stack_depth"), TY_INT)
    g_rtr_mth_ty.insert(sym_intern_str("route_count"), TY_INT)
    g_rtr_mth_ty.insert(sym_intern_str("scroll_x"), TY_FLOAT)
    g_rtr_mth_ty.insert(sym_intern_str("scroll_y"), TY_FLOAT)
    g_rtr_mth_ty.insert(sym_intern_str("can_back"), TY_BOOL)
    g_rtr_mth_ty.insert(sym_intern_str("can_forward"), TY_BOOL)
    g_rtr_mth_ty.insert(sym_intern_str("matches"), TY_BOOL)
    g_rtr_mth_ty.insert(sym_intern_str("is_modal"), TY_BOOL)
    g_rtr_mth_ty.insert(sym_intern_str("path"), TY_STR)
    g_rtr_mth_ty.insert(sym_intern_str("peek_path"), TY_STR)
    g_rtr_mth_ty.insert(sym_intern_str("full_path"), TY_STR)
    g_rtr_mth_ty.insert(sym_intern_str("query_raw"), TY_STR)
    g_rtr_mth_ty.insert(sym_intern_str("query"), TY_STR)
    g_rtr_mth_ty.insert(sym_intern_str("hash"), TY_STR)
    g_rtr_mth_ty.insert(sym_intern_str("param"), TY_STR)
    g_rtr_mth_ty.insert(sym_intern_str("route_at"), TY_STR)
    g_rtr_mth_ty.insert(sym_intern_str("active_tab"), TY_STR)

    g_chk_syms_inited = 1
}

fn chk_ensure_sym_table() {
    let need = sym_count()
    let cur = g_sym_to_loc.len()
    if cur < need {
        g_sym_to_loc.reserve(need - cur)
        var i = cur
        while i < need {
            g_sym_to_loc.push(-1)
            i += 1
        }
    }
}

fn chk_init() {
    chk_init_syms()
    g_proved_preconds = 0
    g_proved_refines = 0
    g_req_unproved_fns.clear()
    g_req_called_fns.clear()
    g_chk_f64_vecs.clear()
    g_chk_ran = 1
    g_chk_fn_has_velem = 0
    g_chk_mod_std_str = g_mod_by_key.get_or("std.str", -2)
    g_chk_mod_std_ui = g_mod_by_key.get_or("std.ui", -1)
    if g_chk_inited == 1 {
        g_eff_map.clear()
        g_global_mut.clear()
        g_global_ty.clear()
        g_impl_fn.clear()
        loc_truncate(0)
        g_chk_str_pool.clear()
        g_snap_fl.clear()
        g_snap_lt.clear()
        g_snap_hr.clear()
        g_snap_lo.clear()
        g_call_mproj_stk.clear()
        g_cur_fn_effs.clear()
        g_active_with_effs.clear()
        g_loop_starts.clear()
        g_active_ref_count = 0
        g_chk_fn_count = 0
        g_chk_cl_hint_p0 = TY_ANY
        g_chk_cl_hint_p1 = TY_ANY
        g_chk_cl_hint_tn0 = 0
        g_chk_last_tn = 0
        g_cur_mod = 0
        g_cur_fn_body = -1
        g_cur_fn_ret_ty = TY_ANY
        chk_ensure_sym_table()
        return
    }
    g_eff_map    = HashMap.with_capacity(32)
    g_global_mut = HashMap.with_capacity(256)
    g_global_ty  = HashMap.with_capacity(256)
    g_impl_fn    = HashMap.with_capacity(256)
    g_sym_to_loc = Vec.with_capacity(sym_count() + 256)
    g_loc_sym    = Vec.with_capacity(128)
    g_loc_prev   = Vec.with_capacity(128)
    g_loc_flags  = Vec.with_capacity(128)
    g_loc_prov   = Vec.with_capacity(128)
    g_loc_borrow = Vec.with_capacity(128)
    g_loc_decl_end = Vec.with_capacity(128)
    g_loc_last_use = Vec.with_capacity(128)
    g_loc_lt_len = Vec.with_capacity(128)
    g_loc_headroom = Vec.with_capacity(128)
    g_loc_len_of = Vec.with_capacity(128)
    g_loc_const  = Vec.with_capacity(128)
    g_loc_ty     = Vec.with_capacity(128)
    g_loc_tname  = Vec.with_capacity(128)
    g_loc_velem  = Vec.with_capacity(128)
    g_loc_stmt_id = Vec.with_capacity(128)
    g_chk_str_pool = StrVec.with_capacity(64)
    g_snap_fl    = Vec.with_capacity(512)
    g_snap_lt    = Vec.with_capacity(512)
    g_snap_hr    = Vec.with_capacity(512)
    g_snap_lo    = Vec.with_capacity(512)
    g_call_mproj_stk = Vec.with_capacity(32)
    g_cur_fn_effs = Vec.with_capacity(16)
    g_active_with_effs = Vec.with_capacity(16)
    g_loop_starts = Vec.with_capacity(16)
    g_active_ref_count = 0
    g_chk_fn_count = 0
    g_chk_cl_hint_p0 = TY_ANY
    g_chk_cl_hint_p1 = TY_ANY
    g_chk_cl_hint_tn0 = 0
    g_chk_last_tn = 0
    g_cur_mod = 0
    g_cur_fn_body = -1
    g_cur_fn_ret_ty = TY_ANY
    chk_ensure_sym_table()
    g_chk_inited = 1
}

@inline
fn loc_find_sym(sym: i64) -> i64 {
    if sym <= 0 || sym >= g_sym_to_loc.len() { return -1 }
    g_sym_to_loc[sym]
}

fn loc_push_ty(sym: i64, flags: i64, prov: i64, lt_len: i64, len_of: i64, cval: i64, ty: i64, tname: i64) {
    let slot = g_loc_flags.len()
    var prev: i64 = -1
    if sym > 0 {
        if sym >= g_sym_to_loc.len() { chk_ensure_sym_table() }
        prev = g_sym_to_loc[sym]
        g_sym_to_loc[sym] = slot
    }
    if (flags & LF_REF) != 0 { g_active_ref_count += 1 }
    g_loc_sym.push(sym)
    g_loc_prev.push(prev)
    g_loc_flags.push(flags)
    g_loc_prov.push(prov)
    g_loc_borrow.push(0)
    g_loc_decl_end.push(0)
    g_loc_last_use.push(0)
    g_loc_lt_len.push(lt_len)
    if lt_len != 0 { g_loc_headroom.push(1) } else { g_loc_headroom.push(0) }
    g_loc_len_of.push(len_of)
    g_loc_const.push(cval)
    g_loc_ty.push(ty)
    g_loc_tname.push(tname)
    g_loc_velem.push(TY_ANY)
    g_loc_stmt_id.push(-1)
}

fn loc_push(sym: i64, flags: i64, prov: i64, lt_len: i64, len_of: i64, cval: i64) {
    loc_push_ty(sym, flags, prov, lt_len, len_of, cval, TY_ANY, 0)
}

fn loc_truncate(mark: i64) {
    let cur = g_loc_flags.len()
    if cur <= mark { return }
    var i: i64 = cur - 1
    while i >= mark {
        let s: i64 = g_loc_sym[i]
        if s > 0 { g_sym_to_loc[s] = g_loc_prev[i] }
        if (g_loc_flags[i] & LF_REF) != 0 { g_active_ref_count -= 1 }
        i -= 1
    }
    g_loc_sym.set_len(mark)
    g_loc_prev.set_len(mark)
    g_loc_flags.set_len(mark)
    g_loc_prov.set_len(mark)
    g_loc_borrow.set_len(mark)
    g_loc_decl_end.set_len(mark)
    g_loc_last_use.set_len(mark)
    g_loc_lt_len.set_len(mark)
    g_loc_headroom.set_len(mark)
    g_loc_len_of.set_len(mark)
    g_loc_const.set_len(mark)
    g_loc_ty.set_len(mark)
    g_loc_tname.set_len(mark)
    g_loc_velem.set_len(mark)
    g_loc_stmt_id.set_len(mark)
}

fn chk_pool_put(s: str) -> i64 {
    if str.len(s) == 0 { return 0 }
    let idx = g_chk_str_pool.len()
    g_chk_str_pool.push(s)
    0 - idx - 1
}

fn chk_pool_str(id: i64) -> str {
    if id == 0 { return "" }
    if id > 0 { return sym_str(id) }
    g_chk_str_pool.get(0 - id - 1)
}

fn chk_vec_elem_ty_from_type(ty: i64) -> i64 {
    if ty < 0 { return TY_ANY }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_REF { return chk_vec_elem_ty_from_type(g_n_i1[ty]) }
    if k == NK_TY_PATH && g_n_sym1[ty] == SYM_VEC && ast_clen(ty) > 0 {
        return chk_ty_from_type_node(ast_child(ty, 0))
    }
    TY_ANY
}

fn chk_vec_elem_ty_from_init(e: i64) -> i64 {
    if e < 0 || g_n_kind[e] != NK_METHOD_CALL { return TY_ANY }
    let r: i64 = g_n_i0[e]
    let ms: i64 = g_n_sym0[e]
    if ms != SYM_NEW && ms != SYM_WITH_CAPACITY && ms != SYM_ZEROED { return TY_ANY }
    if r >= 0 && g_n_kind[r] == NK_INDEX {
        let b: i64 = g_n_i0[r]
        let idx: i64 = g_n_i1[r]
        if b >= 0 && g_n_kind[b] == NK_PATH && g_n_sym0[b] == SYM_VEC && idx >= 0 {
            if g_n_kind[idx] >= NK_TY_PATH && g_n_kind[idx] <= NK_TY_REFINED {
                return chk_ty_from_type_node(idx)
            }
            if g_n_kind[idx] == NK_PATH {
                let fl = sym_flags(g_n_sym0[idx])
                if (fl & SYMF_PRIM_INT) != 0 { return TY_INT }
                if (fl & SYMF_PRIM_FLOAT) != 0 { return TY_FLOAT }
                if (fl & SYMF_PRIM_BOOL) != 0 { return TY_BOOL }
                if (fl & SYMF_PRIM_STR) != 0 { return TY_STR }
                return TY_NAMED
            }
        }
    }
    TY_ANY
}

fn chk_is_vec_init(e: i64) -> bool {
    if e < 0 || g_n_kind[e] != NK_METHOD_CALL { return false }
    let r: i64 = g_n_i0[e]
    let ms: i64 = g_n_sym0[e]
    if ms != SYM_NEW && ms != SYM_WITH_CAPACITY && ms != SYM_ZEROED { return false }
    if r >= 0 && g_n_kind[r] == NK_PATH && g_n_sym0[r] == SYM_VEC { return true }
    if r >= 0 && g_n_kind[r] == NK_INDEX {
        let b: i64 = g_n_i0[r]
        if b >= 0 && g_n_kind[b] == NK_PATH && g_n_sym0[b] == SYM_VEC { return true }
    }
    false
}

fn chk_ty_from_type_node(ty: i64) -> i64 {
    if ty < 0 { return TY_ANY }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_PATH {
        let fl = sym_flags(g_n_sym1[ty])
        if (fl & SYMF_PRIM_INT) != 0 { return TY_INT }
        if (fl & SYMF_PRIM_FLOAT) != 0 { return TY_FLOAT }
        if (fl & SYMF_PRIM_BOOL) != 0 { return TY_BOOL }
        if (fl & SYMF_PRIM_STR) != 0 { return TY_STR }
        if (fl & SYMF_SIMD) != 0 { return TY_SIMD }
        return TY_NAMED
    }
    if k == NK_TY_REF { return chk_ty_from_type_node(g_n_i1[ty]) }
    if k == NK_TY_REFINED { return chk_ty_from_type_node(g_n_i0[ty]) }
    if k == NK_TY_FN { return TY_FN }
    if k == NK_TY_SLICE || k == NK_TY_ARRAY || k == NK_TY_TUPLE { return TY_NAMED }
    TY_ANY
}

fn chk_tname_from_type_node(ty: i64) -> i64 {
    if ty < 0 { return 0 }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_PATH { return g_n_sym1[ty] }
    if k == NK_TY_REF { return chk_tname_from_type_node(g_n_i1[ty]) }
    0
}

fn chk_ty_label(t: i64) -> str {
    if t == TY_INT { return "i64" }
    if t == TY_FLOAT { return "f64" }
    if t == TY_BOOL { return "bool" }
    if t == TY_STR { return "str" }
    if t == TY_FN { return "fn" }
    if t == TY_NAMED { return "struct/container" }
    if t == TY_SIMD { return "simd" }
    "unknown"
}

@inline
fn chk_is_std_mod(mid: i64) -> bool {
    mid >= 0 && mid < g_mod_is_std.len() && g_mod_is_std[mid] != 0
}

fn check_type_node(ty: i64) {
    if ty < 0 { return }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_PATH {
        let cl = ast_clen(ty)
        var i: i64 = 0
        while i < cl { check_type_node(ast_child(ty, i)); i += 1 }
        let full_sym: i64 = g_n_sym0[ty]
        let last_sym: i64 = g_n_sym1[ty]
        if full_sym != last_sym {
            let full = sym_str(full_sym)
            let dot = str.find(full, ".")
            if dot > 0 {
                let alias = str.slice(full, 0, dot)
                let tmod = mod_resolve_alias(g_cur_mod, alias)
                let st: i64 = g_n_start[ty]
                let en: i64 = g_n_end[ty]
                if tmod < 0 {
                    diag_error(
                        "undefined_type",
                        str.concat("unknown module `", str.concat(alias, str.concat("` in type `", str.concat(full, "`")))),
                        st, en,
                        "import the module with `use`"
                    )
                } else {
                    let sym = mod_resolve_member_sym(tmod, last_sym)
                    if sym < 0 {
                        diag_error(
                            "unknown_module_item",
                            str.concat("module `", str.concat(g_mod_key.get(tmod), str.concat("` has no type `", str.concat(sym_str(last_sym), "`")))),
                            st, en, ""
                        )
                    } else if tmod != g_cur_mod && g_res_pub == 0 {
                        diag_error(
                            "private_item",
                            str.concat("type `", str.concat(sym_str(last_sym), str.concat("` in module `", str.concat(g_mod_key.get(tmod), "` is private")))),
                            st, en, "mark it `pub` to access from another module"
                        )
                    }
                }
            }
        } else if (sym_flags(last_sym) & SYMF_MOD_OWNED_RT) != 0 {
            if mod_resolve_local_sym(g_cur_mod, last_sym) < 0 {
                diag_error(
                    "undefined_type",
                    str.concat("type `", str.concat(sym_str(last_sym), "` is not in scope")),
                    g_n_start[ty], g_n_end[ty],
                    "import it from its `std.*` module with `use`"
                )
            }
        }
        return
    }
    if k == NK_TY_REF { check_type_node(g_n_i1[ty]); return }
    if k == NK_TY_REFINED || k == NK_TY_SLICE || k == NK_TY_ARRAY { check_type_node(g_n_i0[ty]); return }
    if k == NK_TY_TUPLE {
        var i: i64 = 0
        while i < ast_clen(ty) { check_type_node(ast_child(ty, i)); i += 1 }
        return
    }
    if k == NK_TY_FN {
        var i: i64 = 0
        while i < ast_clen(ty) { check_type_node(ast_child(ty, i)); i += 1 }
        check_type_node(g_n_i0[ty])
        return
    }
}

fn chk_resolve_struct_node(tsym: i64) -> i64 {
    if tsym <= 0 { return -1 }
    let sym = mod_resolve_local_sym(g_cur_mod, tsym)
    if sym >= 0 && g_n_kind[sym] == NK_STRUCT { return sym }
    // Handle module-qualified struct name `mod.Struct` if ever present
    let s = sym_str(tsym)
    let dot = str.find(s, ".")
    if dot > 0 {
        let alias = str.slice(s, 0, dot)
        let sname = str.slice(s, dot + 1, str.len(s))
        let tmod = mod_resolve_alias(g_cur_mod, alias)
        if tmod >= 0 {
            let ms = mod_resolve_member(tmod, sname)
            if ms >= 0 && g_n_kind[ms] == NK_STRUCT { return ms }
        }
    }
    -1
}

fn chk_find_struct_field(snode: i64, fsym: i64) -> i64 {
    if snode < 0 || g_n_kind[snode] != NK_STRUCT { return -1 }
    let n = ast_clen(snode)
    var i: i64 = 0
    while i < n {
        let f = ast_child(snode, i)
        if g_n_kind[f] == NK_FIELD && g_n_sym0[f] == fsym { return f }
        i += 1
    }
    -1
}

fn chk_impl_method(tsym: i64, msym: i64) -> i64 {
    let owner = chk_resolve_struct_node(tsym)
    if owner < 0 { return -1 }
    let pair = sym_concat_dot(g_n_sym0[owner], msym)
    g_impl_fn.get_or((g_n_mod[owner] << 32) | (pair & 0xFFFFFFFF), -1)
}

fn chk_simd_method_ret_tname(rt_rec: i64, msym: i64) -> i64 {
    if msym == CS_TO_F32X8 || msym == CS_AS_F32X8 { return SYM_F32X8 }
    if msym == CS_TO_F32X16 || msym == CS_AS_F32X16 { return SYM_F32X16 }
    if msym == CS_TO_I32X8 || msym == CS_AS_I32X8 { return SYM_I32X8 }
    if msym == CS_TO_I32X16 { return SYM_I32X16 }
    if msym == CS_AS_I32X4 { return SYM_I32X4 }
    if msym == CS_AS_U8X16 { return SYM_U8X16 }
    if msym == CS_AS_U8X32 { return SYM_U8X32 }
    if msym == CS_CONCAT {
        if rt_rec == SYM_U8X16 { return SYM_U8X32 }
        if rt_rec == SYM_F32X8 { return SYM_F32X16 }
    }
    if msym != SYM_STORE && msym != SYM_STORE_VEC && msym != CS_REDUCE_ADD &&
       msym != CS_REDUCE_MIN && msym != CS_REDUCE_MAX && msym != CS_LANE &&
       msym != CS_DOT_I8 && msym != CS_DOT_U8_I8 && msym != CS_SUM_I8 &&
       msym != CS_DOT_I8_VEC && msym != CS_DOT_U8_I8_VEC &&
       msym != CS_DOT_I8_VEC16 && msym != CS_DOT_U8_I8_VEC16
    {
        return rt_rec
    }
    0
}

fn chk_method_ret_tname(r: i64, msym: i64, r_tn: i64) -> i64 {
    if r >= 0 && g_n_kind[r] == NK_FIELD_ACCESS {
        let base = g_n_i0[r]
        if base >= 0 && g_n_kind[base] == NK_PATH && loc_find_sym(g_n_sym0[base]) < 0 {
            let mid = mod_resolve_alias_sym(g_cur_mod, g_n_sym0[base])
            if mid >= 0 && mid == g_chk_mod_std_ui {
                let pair = sym_concat_dot(g_n_sym0[r], msym)
                let method = g_impl_fn.get_or((mid << 32) | (pair & 0xFFFFFFFF), -1)
                if method >= 0 { return chk_tname_from_type_node(g_n_i1[method]) }
            }
        }
    }
    if r >= 0 && g_n_kind[r] == NK_PATH {
        let rsym: i64 = g_n_sym0[r]
        let rfl = sym_flags(rsym)
        if (rfl & SYMF_SIMD) != 0 { return rsym }
        if (rfl & SYMF_UI_CTOR_SELF) != 0 { return rsym }
        if loc_find_sym(rsym) < 0 {
            let tmod = mod_resolve_alias_sym(g_cur_mod, rsym)
            if tmod >= 0 {
                let sym = mod_resolve_member_sym(tmod, msym)
                if sym >= 0 && g_n_kind[sym] == NK_FN {
                    return chk_tname_from_type_node(g_n_i1[sym])
                }
            } else {
                let method = chk_impl_method(rsym, msym)
                if method >= 0 { return chk_tname_from_type_node(g_n_i1[method]) }
            }
        }
    }
    if r_tn > 0 {
        if msym == CS_WINDOW_L && r_tn == SYM_APP { return SYM_WINDOW }
        if msym == CS_ROUTER_L && r_tn == SYM_ROUTE_CTX { return SYM_ROUTER }
        if msym == SYM_OUTLET && r_tn == SYM_ROUTE_CTX { return SYM_UINODE }
        if msym == SYM_RENDER_VIEW && r_tn == SYM_ROUTER { return SYM_UINODE }
        if r_tn == SYM_STYLE || r_tn == SYM_COLOR || r_tn == SYM_ROUTE { return r_tn }
        if (sym_flags(r_tn) & SYMF_SIMD) != 0 {
            return chk_simd_method_ret_tname(r_tn, msym)
        }
    }
    0
}

fn chk_method_ret_ty(r: i64, msym: i64, recv_ty: i64, r_tn: i64, mod_fn_node: i64) -> i64 {
    if r >= 0 && g_n_kind[r] == NK_PATH {
        let rsym: i64 = g_n_sym0[r]
        if (sym_flags(rsym) & SYMF_SIMD) != 0 && (sym_flags(msym) & SYMF_SIMD_LOAD_MTH) != 0 {
            return TY_SIMD
        }
        if mod_fn_node >= 0 {
            return chk_ty_from_type_node(g_n_i1[mod_fn_node])
        }
    }
    if r_tn == SYM_ROUTE_CTX {
        let rt = g_rctx_mth_ty.get_or(msym, -1)
        if rt >= 0 { return rt }
    } else if r_tn == SYM_ROUTER {
        let rt = g_rtr_mth_ty.get_or(msym, -1)
        if rt >= 0 { return rt }
    }
    let mfl = sym_flags(msym)
    if recv_ty == TY_STR && (mfl & SYMF_STR_OWNED_MTH) != 0 { return TY_STR }
    if recv_ty == TY_SIMD {
        if msym == CS_ANY || msym == CS_ALL_L || msym == CS_NONE { return TY_BOOL }
        if msym == CS_BITMASK || msym == CS_MOVEMASK || msym == CS_COUNT_ONES ||
           msym == CS_FIRST_SET || msym == CS_DOT_I8 || msym == CS_DOT_U8_I8 || msym == CS_SUM_I8 { return TY_INT }
        if msym == CS_REDUCE_ADD || msym == CS_REDUCE_MIN || msym == CS_REDUCE_MAX ||
           msym == CS_LANE || msym == SYM_STORE || msym == SYM_STORE_VEC { return TY_ANY }
        return TY_SIMD
    }
    if (mfl & SYMF_MTH_RET_INT) != 0 { return TY_INT }
    if msym == SYM_STATUS {
        if r >= 0 && g_n_kind[r] == NK_PATH && g_n_sym0[r] == SYM_RESPONSE { return TY_NAMED }
        return TY_INT
    }
    if msym == SYM_FIND && (recv_ty == TY_STR || (r >= 0 && g_n_kind[r] == NK_PATH && g_n_sym0[r] == SYM_STR)) {
        return TY_INT
    }
    if (mfl & SYMF_MTH_RET_BOOL) != 0 { return TY_BOOL }
    if (mfl & SYMF_MTH_RET_STR) != 0 { return TY_STR }
    if (msym == SYM_QUERY || msym == SYM_QUERY_OR) && (r_tn == SYM_REQUEST || r_tn == SYM_ROUTER) {
        return TY_STR
    }
    if (mfl & SYMF_MTH_RET_FLOAT) != 0 { return TY_FLOAT }
    TY_ANY
}

// Standalone inference (only used for Pass 1 const/static initializers & field-assign target)
fn chk_infer_expr_tname(e: i64) -> i64 {
    if e < 0 { return 0 }
    let k: i64 = g_n_kind[e]
    if k == NK_STRUCT_LIT { return g_n_sym0[e] }
    if k == NK_PATH {
        let idx = loc_find_sym(g_n_sym0[e])
        if idx >= 0 { return g_loc_tname[idx] }
        return 0
    }
    if k == NK_IF {
        let tb: i64 = g_n_i1[e]
        if tb >= 0 && g_n_i0[tb] >= 0 { return chk_infer_expr_tname(g_n_i0[tb]) }
        return 0
    }
    if k == NK_BLOCK {
        let t: i64 = g_n_i0[e]
        if t >= 0 { return chk_infer_expr_tname(t) }
        return 0
    }
    if k == NK_UNARY && (g_n_i0[e] == UOP_MUT || g_n_i0[e] == UOP_TAKE) {
        return chk_infer_expr_tname(g_n_i1[e])
    }
    if k == NK_FIELD_ACCESS {
        let base_tn = chk_infer_expr_tname(g_n_i0[e])
        if base_tn > 0 {
            let snode = chk_resolve_struct_node(base_tn)
            let fnode = chk_find_struct_field(snode, g_n_sym0[e])
            if fnode >= 0 { return chk_tname_from_type_node(g_n_i0[fnode]) }
        }
        return 0
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let sym = mod_resolve_local_sym(g_cur_mod, g_n_sym0[cal])
            if sym >= 0 && g_n_kind[sym] == NK_FN {
                return chk_tname_from_type_node(g_n_i1[sym])
            }
        }
        return 0
    }
    if k == NK_BINARY {
        let lt = chk_infer_expr_tname(g_n_i1[e])
        if (sym_flags(lt) & SYMF_SIMD) != 0 { return lt }
        return chk_infer_expr_tname(g_n_i2[e])
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let msym: i64 = g_n_sym0[e]
        return chk_method_ret_tname(r, msym, chk_infer_expr_tname(r))
    }
    0
}

fn chk_infer_expr_ty(e: i64) -> i64 {
    if e < 0 { return TY_ANY }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT || k == NK_LIT_CHAR || k == NK_LIT_BYTE { return TY_INT }
    if k == NK_LIT_FLOAT { return TY_FLOAT }
    if k == NK_LIT_BOOL || k == NK_IS { return TY_BOOL }
    if k == NK_LIT_STR || k == NK_LIT_CSTR || k == NK_LIT_TAGSTR || k == NK_INTERP_STR { return TY_STR }
    if k == NK_VIEW { return if g_n_i0[e] == VIEW_UI { TY_NAMED } else { TY_STR } }
    if k == NK_CLOSURE { return TY_FN }
    if k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE || k == NK_LIT_BSTR { return TY_NAMED }
    if k == NK_CAST { return chk_ty_from_type_node(g_n_i1[e]) }
    if k == NK_PATH {
        let nsym: i64 = g_n_sym0[e]
        let idx = loc_find_sym(nsym)
        if idx >= 0 { return g_loc_ty[idx] }
        let sym = mod_resolve_local_sym(g_cur_mod, nsym)
        if sym >= 0 {
            let sk: i64 = g_n_kind[sym]
            if sk == NK_FN {
                if (g_n_i0[sym] & FN_HAS_REQ) != 0 { g_req_unproved_fns.insert(sym) }
                return TY_FN
            }
            if sk == NK_CONST || sk == NK_STATIC {
                return g_global_ty.get_or((g_res_mod << 32) | (g_res_sym & 0xFFFFFFFF), TY_ANY)
            }
        }
        return TY_ANY
    }
    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        let it = chk_infer_expr_ty(g_n_i1[e])
        if op == UOP_NOT { return TY_BOOL }
        if op == UOP_BITNOT { return if it == TY_SIMD { TY_SIMD } else { TY_INT } }
        return it
    }
    if k == NK_FIELD_ACCESS {
        let base_tn = chk_infer_expr_tname(g_n_i0[e])
        if base_tn > 0 {
            let snode = chk_resolve_struct_node(base_tn)
            let fnode = chk_find_struct_field(snode, g_n_sym0[e])
            if fnode >= 0 { return chk_ty_from_type_node(g_n_i0[fnode]) }
        }
        return TY_ANY
    }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        if op == BOP_COALESCE { return chk_infer_expr_ty(g_n_i1[e]) }
        if op >= BOP_EQ && op <= BOP_OR { return TY_BOOL }
        let lt = chk_infer_expr_ty(g_n_i1[e])
        let rt = chk_infer_expr_ty(g_n_i2[e])
        if lt == TY_SIMD || rt == TY_SIMD { return TY_SIMD }
        if op == BOP_ADD && lt == TY_STR && rt == TY_STR { return TY_STR }
        if lt == TY_FLOAT || rt == TY_FLOAT { return TY_FLOAT }
        if lt == TY_INT && rt == TY_INT { return TY_INT }
        return TY_ANY
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let csym: i64 = g_n_sym0[cal]
            if csym == SYM_SIZEOF || csym == SYM_ALIGNOF { return TY_INT }
            let sym = mod_resolve_local_sym(g_cur_mod, csym)
            if sym >= 0 && g_n_kind[sym] == NK_FN {
                return chk_ty_from_type_node(g_n_i1[sym])
            }
        }
        return TY_ANY
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let msym: i64 = g_n_sym0[e]
        var mod_fn_node: i64 = -1
        if r >= 0 && g_n_kind[r] == NK_PATH && loc_find_sym(g_n_sym0[r]) < 0 {
            let tmod = mod_resolve_alias_sym(g_cur_mod, g_n_sym0[r])
            if tmod >= 0 {
                let sym = mod_resolve_member_sym(tmod, msym)
                if sym >= 0 && g_n_kind[sym] == NK_FN { mod_fn_node = sym }
            }
        }
        let r_tn = chk_infer_expr_tname(r)
        let recv_ty = chk_infer_expr_ty(r)
        return chk_method_ret_ty(r, msym, recv_ty, r_tn, mod_fn_node)
    }
    if k == NK_IF {
        let tb: i64 = g_n_i1[e]
        if tb >= 0 && g_n_i0[tb] >= 0 { return chk_infer_expr_ty(g_n_i0[tb]) }
    }
    if k == NK_BLOCK {
        if g_n_i0[e] >= 0 { return chk_infer_expr_ty(g_n_i0[e]) }
    }
    if k == NK_COMPTIME || k == NK_TRY {
        return chk_infer_expr_ty(g_n_i0[e])
    }
    TY_ANY
}

@inline
fn chk_types_compat(expected: i64, actual: i64) -> bool {
    expected == TY_ANY || actual == TY_ANY || expected == actual
}

fn has_effect_in_scope(eff_sym: i64) -> bool {
    if g_cur_fn_is_main_or_test != 0 { return true }
    var i: i64 = 0
    let n = g_cur_fn_effs.len()
    while i < n {
        let e: i64 = g_cur_fn_effs[i]
        if e == eff_sym || e == SYM_IO || e == SYM_ALL { return true }
        i += 1
    }
    i = 0
    let m = g_active_with_effs.len()
    while i < m {
        let e: i64 = g_active_with_effs[i]
        if e == eff_sym || e == SYM_IO || e == SYM_ALL { return true }
        i += 1
    }
    false
}

// ---------------------------------------------------------------------------
// Compile-Time Tagged String Validation (`re"..."`, `sql"..."`)
// ---------------------------------------------------------------------------
fn check_regex_literal(pat: str, st: i64, en: i64) {
    let pb = Bytes.from_str(pat)
    let n = pb.len()
    var paren: i64 = 0
    var in_class = false
    var i: i64 = 0
    while i < n {
        let c = pb[i]
        if c == 92 {
            if i + 1 >= n {
                diag_error("invalid_regex", "trailing escape `\\` in regex literal", st, en, "")
                return
            }
            i += 2
            continue
        }
        if in_class {
            if c == 93 { in_class = false }
        } else {
            if c == 91 { in_class = true }
            else if c == 40 { paren += 1 }
            else if c == 41 {
                paren -= 1
                if paren < 0 {
                    diag_error("invalid_regex", "unmatched `)` in regex literal", st, en, "")
                    return
                }
            }
        }
        i += 1
    }
    if in_class {
        diag_error("invalid_regex", "unclosed character class `[` in regex literal", st, en, "")
    }
    if paren != 0 {
        diag_error("invalid_regex", "unclosed group `(` in regex literal", st, en, "")
    }
}

fn check_sql_literal(query: str, has_interp: i64, st: i64, en: i64) {
    if has_interp != 0 {
        let qb = Bytes.from_str(query)
        let n = qb.len()
        var in_sq = false
        var i: i64 = 0
        while i < n {
            let c = qb[i]
            if c == 39 { in_sq = !in_sq }
            if in_sq && c == 36 {
                diag_error("sql_injection", "interpolated variable inside SQL string quote risks SQL injection", st, en, "use parameterized `$$var` outside single quotes")
                return
            }
            i += 1
        }
    }
}

// ---------------------------------------------------------------------------
// Place Mutability, Borrow Root, and DBM Helpers
// ---------------------------------------------------------------------------
fn root_place_sym(e: i64) -> i64 {
    if e < 0 { return 0 }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH { return g_n_sym0[e] }
    if k == NK_FIELD_ACCESS || k == NK_INDEX { return root_place_sym(g_n_i0[e]) }
    if k == NK_UNARY && (g_n_i0[e] == UOP_MUT || g_n_i0[e] == UOP_TAKE) {
        return root_place_sym(g_n_i1[e])
    }
    0
}

fn place_proj_key(e: i64) -> str {
    if e < 0 { return "" }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH { return sym_str(g_n_sym0[e]) }
    if k == NK_FIELD_ACCESS {
        let base = place_proj_key(g_n_i0[e])
        if str.len(base) == 0 { return "" }
        return str.concat(base, str.concat(".", sym_str(g_n_sym0[e])))
    }
    if k == NK_INDEX { return place_proj_key(g_n_i0[e]) }
    if k == NK_UNARY && (g_n_i0[e] == UOP_MUT || g_n_i0[e] == UOP_TAKE) {
        return place_proj_key(g_n_i1[e])
    }
    ""
}

fn collect_ref_borrow_projs(init_e: i64) -> i64 {
    if init_e < 0 { return 0 }
    let k: i64 = g_n_kind[init_e]
    if k == NK_UNARY && g_n_i0[init_e] == UOP_MUT {
        return collect_ref_borrow_projs(g_n_i1[init_e])
    }
    if k == NK_PATH {
        let psym: i64 = g_n_sym0[init_e]
        let idx = loc_find_sym(psym)
        if idx >= 0 && (g_loc_flags[idx] & LF_REF) != 0 {
            let bp: i64 = g_loc_borrow[idx]
            if bp != 0 { return bp }
        }
        return psym
    }
    let pk = place_proj_key(init_e)
    if str.len(pk) > 0 { return chk_pool_put(pk) }
    if k == NK_CALL || k == NK_METHOD_CALL {
        var sb = StringBuilder.with_capacity(32)
        if k == NK_METHOD_CALL {
            let rp = place_proj_key(g_n_i0[init_e])
            if str.len(rp) > 0 && loc_find_sym(root_place_sym(g_n_i0[init_e])) >= 0 {
                sb.push_str(rp)
            }
        }
        let n = ast_clen(init_e)
        var i: i64 = 0
        while i < n {
            let av: i64 = g_n_i0[ast_child(init_e, i)]
            let ap = place_proj_key(av)
            if str.len(ap) > 0 && loc_find_sym(root_place_sym(av)) >= 0 {
                if sb.len() > 0 { sb.push_byte(44) }
                sb.push_str(ap)
            }
            i += 1
        }
        return chk_pool_put(sb.finish())
    }
    0
}

fn places_overlap(a: str, b: str) -> bool {
    if str.len(a) == 0 || str.len(b) == 0 { return false }
    if str.eq(a, b) { return true }
    let ap = str.concat(a, ".")
    if str.starts_with(b, ap) { return true }
    let bp = str.concat(b, ".")
    if str.starts_with(a, bp) { return true }
    false
}

fn borrow_list_overlaps(proj_list: str, target_proj: str) -> bool {
    if str.len(proj_list) == 0 || str.len(target_proj) == 0 { return false }
    if str.find(proj_list, ",") < 0 {
        return places_overlap(proj_list, target_proj)
    }
    let parts = str.split(proj_list, ",")
    var i: i64 = 0
    while i < parts.len() {
        if places_overlap(parts.get(i), target_proj) { return true }
        i += 1
    }
    false
}

fn find_last_use_after(node: i64, name_sym: i64, decl_end: i64) -> i64 {
    if node < 0 { return 0 }
    let k: i64 = g_n_kind[node]
    if k == NK_PATH {
        if g_n_start[node] > decl_end && g_n_sym0[node] == name_sym {
            return g_n_end[node]
        }
        return 0
    }
    var best: i64 = 0
    if k == NK_BLOCK {
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n {
            let st = ast_child(node, i)
            let sk: i64 = g_n_kind[st]
            if (sk == NK_STMT_LET || sk == NK_STMT_VAR) && g_n_start[st] > decl_end && g_n_sym0[st] == name_sym {
                let u0 = find_last_use_after(g_n_i1[st], name_sym, decl_end)
                if u0 > best { best = u0 }
                return best
            }
            let u = find_last_use_after(st, name_sym, decl_end)
            if u > best { best = u }
            i += 1
        }
        let tu = find_last_use_after(g_n_i0[node], name_sym, decl_end)
        if tu > best { best = tu }
        return best
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        return find_last_use_after(g_n_i1[node], name_sym, decl_end)
    }
    if k == NK_STMT_EXPR || k == NK_STMT_DEFER || k == NK_RETURN || k == NK_THROW ||
       k == NK_BECOME || k == NK_BREAK || k == NK_TRY || k == NK_COMPTIME ||
       k == NK_LOOP || k == NK_FIELD_ACCESS || k == NK_CAST || k == NK_IS ||
       k == NK_VNODE_TEXT || k == NK_VNODE_RAW || k == NK_VNODE_COMP ||
       k == NK_VNODE_STMT || k == NK_VNODE_CODE || k == NK_VATTR
    {
        return find_last_use_after(g_n_i0[node], name_sym, decl_end)
    }
    if k == NK_STMT_ASSERT || k == NK_STMT_CHECK || k == NK_INDEX || k == NK_WHILE || k == NK_RANGE || k == NK_CATCH {
        let u0 = find_last_use_after(g_n_i0[node], name_sym, decl_end)
        let u1 = find_last_use_after(g_n_i1[node], name_sym, decl_end)
        return if u0 > u1 { u0 } else { u1 }
    }
    if k == NK_FOR {
        let u0 = find_last_use_after(g_n_i0[node], name_sym, decl_end)
        if g_n_start[node] > decl_end && g_n_sym0[node] == name_sym { return u0 }
        let u1 = find_last_use_after(g_n_i1[node], name_sym, decl_end)
        return if u0 > u1 { u0 } else { u1 }
    }
    if k == NK_UNARY {
        return find_last_use_after(g_n_i1[node], name_sym, decl_end)
    }
    if k == NK_BINARY || k == NK_ASSIGN {
        let u1 = find_last_use_after(g_n_i1[node], name_sym, decl_end)
        let u2 = find_last_use_after(g_n_i2[node], name_sym, decl_end)
        return if u1 > u2 { u1 } else { u2 }
    }
    if k == NK_IF {
        let u0 = find_last_use_after(g_n_i0[node], name_sym, decl_end)
        let u1 = find_last_use_after(g_n_i1[node], name_sym, decl_end)
        let u2 = find_last_use_after(g_n_i2[node], name_sym, decl_end)
        best = u0
        if u1 > best { best = u1 }
        if u2 > best { best = u2 }
        return best
    }
    if k == NK_MATCH {
        best = find_last_use_after(g_n_i0[node], name_sym, decl_end)
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n {
            let arm = ast_child(node, i)
            let ug = find_last_use_after(g_n_i1[arm], name_sym, decl_end)
            let ub = find_last_use_after(g_n_i2[arm], name_sym, decl_end)
            if ug > best { best = ug }
            if ub > best { best = ub }
            i += 1
        }
        return best
    }
    if k == NK_CALL || k == NK_METHOD_CALL {
        best = find_last_use_after(g_n_i0[node], name_sym, decl_end)
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n {
            let u = find_last_use_after(g_n_i0[ast_child(node, i)], name_sym, decl_end)
            if u > best { best = u }
            i += 1
        }
        return best
    }
    if k == NK_WITH || k == NK_HANDLE {
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n {
            let u = find_last_use_after(ast_child(node, i), name_sym, decl_end)
            if u > best { best = u }
            i += 1
        }
        let ub = find_last_use_after(g_n_i0[node], name_sym, decl_end)
        if ub > best { best = ub }
        return best
    }
    if k == NK_CLOSURE {
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n {
            let p = ast_child(node, i)
            if g_n_kind[p] == NK_PARAM && g_n_sym0[p] == name_sym { return 0 }
            i += 1
        }
        return find_last_use_after(g_n_i0[node], name_sym, decl_end)
    }
    if k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE || k == NK_INTERP_STR ||
       k == NK_VIEW || k == NK_VNODE_ELEM || k == NK_VNODE_IF || k == NK_VNODE_FOR
    {
        if k == NK_VNODE_IF || k == NK_VNODE_FOR {
            let u0 = find_last_use_after(g_n_i0[node], name_sym, decl_end)
            if u0 > best { best = u0 }
        }
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n {
            let ch = ast_child(node, i)
            var u: i64 = 0
            if k == NK_STRUCT_LIT && g_n_kind[ch] == NK_ARG {
                u = find_last_use_after(g_n_i0[ch], name_sym, decl_end)
            } else {
                u = find_last_use_after(ch, name_sym, decl_end)
            }
            if u > best { best = u }
            i += 1
        }
        return best
    }
    0
}

fn ref_is_live_at(idx: i64, site_st: i64) -> bool {
    let lu: i64 = g_loc_last_use[idx]
    if lu <= 0 { return false }
    if site_st < lu { return true }
    let de: i64 = g_loc_decl_end[idx]
    var li: i64 = 0
    while li < g_loop_starts.len() {
        let lst: i64 = g_loop_starts[li]
        if de < lst && lu >= lst { return true }
        li += 1
    }
    false
}

fn check_active_borrows(target: i64, only_mut_refs: bool, st: i64, en: i64) {
    if g_active_ref_count == 0 { return }
    let proj = place_proj_key(target)
    if str.len(proj) == 0 { return }
    let rroot_sym = root_place_sym(target)
    var i: i64 = 0
    let n = g_loc_flags.len()
    while i < n {
        let fl: i64 = g_loc_flags[i]
        if (fl & LF_REF) != 0 {
            let rsym: i64 = g_loc_sym[i]
            if rsym != rroot_sym {
                if !only_mut_refs || (fl & LF_MUT) != 0 {
                    let bproj = chk_pool_str(g_loc_borrow[i])
                    if borrow_list_overlaps(bproj, proj) && ref_is_live_at(i, st) {
                        diag_error(
                            "borrow_conflict",
                            str.concat("cannot mutate or re-borrow `", str.concat(proj, str.concat("` while reference `", str.concat(sym_str(rsym), "` is still live")))),
                            st, en,
                            "finish using the reference before mutating the borrowed value, or copy the value out first"
                        )
                        return
                    }
                }
            }
        }
        i += 1
    }
}

// ---------------------------------------------------------------------------
// Zero-Allocation Sound DBM Fact Helpers (Integer SymIds for single vecs!)
// ---------------------------------------------------------------------------
@inline
fn dbm_id_has(id: i64, vsym: i64) -> bool {
    if id == 0 || vsym <= 0 { return false }
    if id > 0 { return id == vsym }
    let list = g_chk_str_pool.get(0 - id - 1)
    let hay = str.concat("|", str.concat(list, "|"))
    let ned = str.concat("|", str.concat(sym_str(vsym), "|"))
    str.find(hay, ned) >= 0
}

fn dbm_id_add(id: i64, vsym: i64) -> i64 {
    if vsym <= 0 { return id }
    if id == 0 { return vsym }
    if id == vsym { return id }
    if dbm_id_has(id, vsym) { return id }
    chk_pool_put(str.concat(chk_pool_str(id), str.concat("|", sym_str(vsym))))
}

@inline
fn dbm_id_eq(a: i64, b: i64) -> bool {
    if a == b { return true }
    if a < 0 && b < 0 { return str.eq(g_chk_str_pool.get(0 - a - 1), g_chk_str_pool.get(0 - b - 1)) }
    false
}

fn dbm_record_lt_len(lidx: i64, vsym: i64, span_w: i64) {
    let cur: i64 = g_loc_lt_len[lidx]
    if cur == 0 || cur == vsym {
        g_loc_lt_len[lidx] = vsym
        if span_w > g_loc_headroom[lidx] { g_loc_headroom[lidx] = span_w }
    } else {
        g_loc_lt_len[lidx] = dbm_id_add(cur, vsym)
        if span_w < g_loc_headroom[lidx] { g_loc_headroom[lidx] = span_w }
    }
}

fn dbm_invalidate_vec_len(vsym: i64) {
    if vsym <= 0 { return }
    var i: i64 = 0
    let n = g_loc_flags.len()
    while i < n {
        if dbm_id_has(g_loc_lt_len[i], vsym) {
            g_loc_lt_len[i] = 0
            g_loc_headroom[i] = 0
        }
        if dbm_id_has(g_loc_len_of[i], vsym) { g_loc_len_of[i] = 0 }
        i += 1
    }
}

fn dbm_invalidate_vec_len_eq(vsym: i64) {
    if vsym <= 0 { return }
    var i: i64 = 0
    let n = g_loc_flags.len()
    while i < n {
        if dbm_id_has(g_loc_len_of[i], vsym) { g_loc_len_of[i] = 0 }
        i += 1
    }
}

fn dbm_invalidate_var_slot(idx: i64) {
    if idx < 0 || idx >= g_loc_flags.len() { return }
    g_loc_flags[idx] = g_loc_flags[idx] & ~LF_DBM_MASK
    g_loc_lt_len[idx] = 0
    g_loc_headroom[idx] = 0
    g_loc_len_of[idx] = 0
    dbm_invalidate_vec_len(g_loc_sym[idx])
}

fn dbm_invalidate_borrowed_targets(ref_idx: i64) {
    if g_active_ref_count == 0 { return }
    if ref_idx < 0 || ref_idx >= g_loc_flags.len() { return }
    if (g_loc_flags[ref_idx] & LF_REF) == 0 { return }
    let bid: i64 = g_loc_borrow[ref_idx]
    if bid == 0 { return }
    if bid > 0 {
        let tidx = loc_find_sym(bid)
        if tidx >= 0 && tidx != ref_idx { dbm_invalidate_var_slot(tidx) }
        return
    }
    let bproj = g_chk_str_pool.get(0 - bid - 1)
    let parts = str.split(bproj, ",")
    var i: i64 = 0
    while i < parts.len() {
        let p = parts.get(i)
        let dot = str.find(p, ".")
        let rn = if dot > 0 { str.slice(p, 0, dot) } else { p }
        let tidx = loc_find_sym(sym_intern_str(rn))
        if tidx >= 0 && tidx != ref_idx {
            dbm_invalidate_var_slot(tidx)
        }
        i += 1
    }
}

fn dbm_invalidate_var(vsym: i64) {
    if vsym <= 0 { return }
    let idx = loc_find_sym(vsym)
    if idx >= 0 {
        dbm_invalidate_var_slot(idx)
        dbm_invalidate_borrowed_targets(idx)
    } else {
        dbm_invalidate_vec_len(vsym)
    }
}

fn dbm_has_any_facts(limit: i64) -> bool {
    var i: i64 = 0
    while i < limit {
        if (g_loc_flags[i] & LF_DBM_MASK) != 0 || g_loc_lt_len[i] != 0 || g_loc_len_of[i] != 0 {
            return true
        }
        i += 1
    }
    false
}

fn dbm_prescan_loop_mutations(node: i64, limit: i64) {
    if node < 0 { return }
    let k: i64 = g_n_kind[node]
    if k == NK_ASSIGN {
        let target: i64 = g_n_i1[node]
        let aop: i64 = g_n_i0[node]
        let val: i64 = g_n_i2[node]
        let rsym = root_place_sym(target)
        let idx = loc_find_sym(rsym)
        if idx >= 0 && idx < limit {
            if aop == AOP_ADD && g_n_kind[target] == NK_PATH && is_expr_nonneg(val) {
                g_loc_flags[idx] = g_loc_flags[idx] & ~(LF_NONZERO | LF_POS | LF_HAS_CONST)
                g_loc_lt_len[idx] = 0
                g_loc_headroom[idx] = 0
                g_loc_len_of[idx] = 0
            } else if g_n_kind[target] == NK_INDEX {
                dbm_invalidate_borrowed_targets(idx)
            } else {
                dbm_invalidate_var_slot(idx)
                dbm_invalidate_borrowed_targets(idx)
            }
        }
        dbm_prescan_loop_mutations(val, limit)
        return
    }
    if k == NK_METHOD_CALL {
        let recv: i64 = g_n_i0[node]
        let msym: i64 = g_n_sym0[node]
        let mfl = sym_flags(msym)
        let rsym = root_place_sym(recv)
        if rsym > 0 {
            if (mfl & SYMF_SHRINKING_MTH) != 0 {
                dbm_invalidate_vec_len(rsym)
            } else if (mfl & SYMF_MUTATING_MTH) != 0 {
                dbm_invalidate_vec_len_eq(rsym)
            }
        }
        dbm_prescan_loop_mutations(recv, limit)
        let is_simd_inplace_store = (msym == SYM_STORE || msym == SYM_STORE_VEC) &&
            (sym_flags(chk_infer_expr_tname(recv)) & SYMF_SIMD) != 0
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n {
            let arg = ast_child(node, i)
            let av: i64 = g_n_i0[arg]
            if g_n_i1[arg] == PM_MUT && !is_simd_inplace_store {
                let aidx = loc_find_sym(root_place_sym(av))
                if aidx >= 0 && aidx < limit {
                    dbm_invalidate_var_slot(aidx)
                    dbm_invalidate_borrowed_targets(aidx)
                }
            }
            dbm_prescan_loop_mutations(av, limit)
            i += 1
        }
        return
    }
    if k == NK_CALL {
        var fn_node: i64 = -1
        let cal: i64 = g_n_i0[node]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let sym = mod_resolve_local_sym(g_cur_mod, g_n_sym0[cal])
            if sym >= 0 && g_n_kind[sym] == NK_FN { fn_node = sym }
        }
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n {
            let arg = ast_child(node, i)
            let av: i64 = g_n_i0[arg]
            var is_mut_arg = g_n_i1[arg] == PM_MUT
            if !is_mut_arg && fn_node >= 0 {
                var pi: i64 = 0
                var pcnt: i64 = 0
                let fcl = ast_clen(fn_node)
                while pi < fcl {
                    let ch = ast_child(fn_node, pi)
                    if g_n_kind[ch] == NK_PARAM {
                        if pcnt == i {
                            if g_n_i0[ch] == PM_MUT { is_mut_arg = true }
                            break
                        }
                        pcnt += 1
                    }
                    pi += 1
                }
            }
            if is_mut_arg {
                let aidx = loc_find_sym(root_place_sym(av))
                if aidx >= 0 && aidx < limit {
                    dbm_invalidate_var_slot(aidx)
                    dbm_invalidate_borrowed_targets(aidx)
                }
            }
            dbm_prescan_loop_mutations(av, limit)
            i += 1
        }
        return
    }
    if k == NK_BLOCK {
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n { dbm_prescan_loop_mutations(ast_child(node, i), limit); i += 1 }
        dbm_prescan_loop_mutations(g_n_i0[node], limit)
        return
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR { dbm_prescan_loop_mutations(g_n_i1[node], limit); return }
    if k == NK_STMT_EXPR || k == NK_STMT_DEFER || k == NK_RETURN || k == NK_THROW ||
       k == NK_BECOME || k == NK_BREAK || k == NK_TRY || k == NK_LOOP || k == NK_WITH || k == NK_HANDLE
    {
        dbm_prescan_loop_mutations(g_n_i0[node], limit)
        return
    }
    if k == NK_WHILE || k == NK_FOR || k == NK_CATCH || k == NK_STMT_CHECK || k == NK_STMT_ASSERT {
        dbm_prescan_loop_mutations(g_n_i0[node], limit)
        dbm_prescan_loop_mutations(g_n_i1[node], limit)
        return
    }
    if k == NK_IF {
        dbm_prescan_loop_mutations(g_n_i0[node], limit)
        dbm_prescan_loop_mutations(g_n_i1[node], limit)
        dbm_prescan_loop_mutations(g_n_i2[node], limit)
        return
    }
    if k == NK_MATCH {
        dbm_prescan_loop_mutations(g_n_i0[node], limit)
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n {
            let arm = ast_child(node, i)
            dbm_prescan_loop_mutations(g_n_i1[arm], limit)
            dbm_prescan_loop_mutations(g_n_i2[arm], limit)
            i += 1
        }
        return
    }
}

fn check_place_mutable(e: i64, st: i64, en: i64) {
    let rsym = root_place_sym(e)
    if rsym <= 0 { return }
    let idx = loc_find_sym(rsym)
    if idx >= 0 {
        let fl: i64 = g_loc_flags[idx]
        if (fl & LF_MUT) == 0 {
            let rname = sym_str(rsym)
            if (fl & LF_REF) != 0 {
                diag_error(
                    "cannot_mutate_ref",
                    str.concat("cannot mutate through immutable reference `", str.concat(rname, "`")),
                    st, en,
                    "bind a mutable reference (`var &r = mut place`) or clone explicitly"
                )
            } else {
                diag_error(
                    "cannot_mutate_immutable",
                    str.concat("cannot mutate immutable binding `", str.concat(rname, "` (declared with `let` or read-borrow parameter)")),
                    st, en,
                    str.concat("declare `", str.concat(rname, "` with `var` or take `mut`"))
                )
            }
        }
        return
    }
    let gsym = mod_resolve_local_sym(g_cur_mod, rsym)
    if gsym >= 0 {
        let gm = g_global_mut.get_or((g_res_mod << 32) | (g_res_sym & 0xFFFFFFFF), 0)
        if gm == 1 {
            diag_error(
                "cannot_mutate_immutable",
                str.concat("cannot mutate immutable global `", str.concat(sym_str(rsym), "`")),
                st, en,
                "declare with `static mut`"
            )
        }
    }
}

fn mark_moved(e: i64, st: i64, en: i64) {
    if e < 0 { return }
    if g_n_kind[e] == NK_PATH {
        let nsym: i64 = g_n_sym0[e]
        let idx = loc_find_sym(nsym)
        if idx >= 0 {
            let fl: i64 = g_loc_flags[idx]
            if (fl & LF_MOVED) != 0 {
                diag_error("use_after_move", str.concat("use of moved value `", str.concat(sym_str(nsym), "`")), st, en, "")
            } else {
                g_loc_flags[idx] = fl | LF_MOVED
            }
        }
    }
}

// Check if `e` is `<vec>.len()` and return `<vec>` SymId (or pooled multi-vec id), else `0`
fn expr_len_of_vec(e: i64) -> i64 {
    if e < 0 { return 0 }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH {
        let idx = loc_find_sym(g_n_sym0[e])
        if idx >= 0 { return g_loc_len_of[idx] }
        return 0
    }
    if k == NK_METHOD_CALL && g_n_sym0[e] == SYM_LEN {
        let cl = ast_clen(e)
        if cl == 0 {
            let r: i64 = g_n_i0[e]
            if r >= 0 && g_n_kind[r] == NK_PATH { return g_n_sym0[r] }
        } else if cl == 1 {
            let r = g_n_i0[e]
            let base = g_n_i0[ast_child(e, 0)]
            if r >= 0 && g_n_kind[r] == NK_PATH && loc_find_sym(g_n_sym0[r]) < 0 &&
                mod_resolve_alias_sym(g_cur_mod, g_n_sym0[r]) == g_chk_mod_std_str &&
                base >= 0 && g_n_kind[base] == NK_PATH
            {
                return g_n_sym0[base]
            }
        }
    }
    0
}

fn dbm_record_lt_len_id(lidx: i64, vid: i64, span_w: i64) {
    if vid == 0 { return }
    if vid > 0 {
        dbm_record_lt_len(lidx, vid, span_w)
        return
    }
    // Multi-vec `len_of` alias (`a|b`): merge each name
    let cur: i64 = g_loc_lt_len[lidx]
    let s = g_chk_str_pool.get(0 - vid - 1)
    if cur == 0 {
        g_loc_lt_len[lidx] = vid
        if span_w > g_loc_headroom[lidx] { g_loc_headroom[lidx] = span_w }
    } else if dbm_id_eq(cur, vid) {
        if span_w > g_loc_headroom[lidx] { g_loc_headroom[lidx] = span_w }
    } else {
        g_loc_lt_len[lidx] = chk_pool_put(str.concat(chk_pool_str(cur), str.concat("|", s)))
        if span_w < g_loc_headroom[lidx] { g_loc_headroom[lidx] = span_w }
    }
}

fn dbm_add_len_of_id(lidx: i64, vid: i64) {
    if vid == 0 { return }
    if vid > 0 {
        g_loc_len_of[lidx] = dbm_id_add(g_loc_len_of[lidx], vid)
        return
    }
    let cur: i64 = g_loc_len_of[lidx]
    if cur == 0 { g_loc_len_of[lidx] = vid }
    else if !dbm_id_eq(cur, vid) {
        g_loc_len_of[lidx] = chk_pool_put(str.concat(chk_pool_str(cur), str.concat("|", g_chk_str_pool.get(0 - vid - 1))))
    }
}

fn cond_can_narrow_or_bind(cond: i64) -> bool {
    if cond < 0 { return false }
    let k: i64 = g_n_kind[cond]
    if k == NK_IS { return true }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[cond]
        return op == BOP_AND || op == BOP_LT || op == BOP_LE || op == BOP_GT || op == BOP_GE || op == BOP_NE
    }
    if k == NK_METHOD_CALL {
        let ms: i64 = g_n_sym0[cond]
        return ast_clen(cond) == 1 && (ms == SYM_LIKELY || ms == SYM_UNLIKELY)
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[cond]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let cs: i64 = g_n_sym0[cal]
            return ast_clen(cond) == 1 && (cs == SYM_LIKELY || cs == SYM_UNLIKELY)
        }
    }
    false
}

fn apply_dbm_guard(cond: i64) {
    if cond < 0 { return }
    let k: i64 = g_n_kind[cond]
    if k == NK_METHOD_CALL && ast_clen(cond) == 1 {
        let ms: i64 = g_n_sym0[cond]
        if ms == SYM_LIKELY || ms == SYM_UNLIKELY {
            apply_dbm_guard(g_n_i0[ast_child(cond, 0)])
            return
        }
    }
    if k == NK_CALL && ast_clen(cond) == 1 {
        let cal: i64 = g_n_i0[cond]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let cs: i64 = g_n_sym0[cal]
            if cs == SYM_LIKELY || cs == SYM_UNLIKELY {
                apply_dbm_guard(g_n_i0[ast_child(cond, 0)])
                return
            }
        }
    }
    if k != NK_BINARY { return }
    let op: i64 = g_n_i0[cond]
    let lhs: i64 = g_n_i1[cond]
    let rhs: i64 = g_n_i2[cond]

    if op == BOP_AND {
        apply_dbm_guard(lhs)
        apply_dbm_guard(rhs)
        return
    }
    if lhs < 0 || rhs < 0 { return }

    let lk: i64 = g_n_kind[lhs]
    let rk: i64 = g_n_kind[rhs]

    if (op == BOP_LT || op == BOP_LE) && lk == NK_PATH {
        let lidx = loc_find_sym(g_n_sym0[lhs])
        if lidx >= 0 {
            let vid = expr_len_of_vec(rhs)
            if vid != 0 {
                if op == BOP_LT { dbm_record_lt_len_id(lidx, vid, 1) }
                else { dbm_add_len_of_id(lidx, vid) }
            }
        }
    }
    if (op == BOP_LE || op == BOP_LT) && lk == NK_BINARY && g_n_i0[lhs] == BOP_ADD {
        let bl: i64 = g_n_i1[lhs]
        let br: i64 = g_n_i2[lhs]
        if bl >= 0 && br >= 0 && g_n_kind[bl] == NK_PATH && g_n_kind[br] == NK_LIT_INT {
            var span_w: i64 = g_n_i0[br]
            if op == BOP_LT { span_w += 1 }
            if span_w >= 1 {
                let lidx = loc_find_sym(g_n_sym0[bl])
                if lidx >= 0 {
                    let vid = expr_len_of_vec(rhs)
                    if vid != 0 { dbm_record_lt_len_id(lidx, vid, span_w) }
                }
            }
        }
    }
    if op == BOP_GE && lk == NK_PATH && rk == NK_LIT_INT && g_n_i0[rhs] >= 0 {
        let lidx = loc_find_sym(g_n_sym0[lhs])
        if lidx >= 0 {
            let fl: i64 = g_loc_flags[lidx]
            if g_n_i0[rhs] > 0 { g_loc_flags[lidx] = fl | LF_NONNEG | LF_POS | LF_NONZERO }
            else { g_loc_flags[lidx] = fl | LF_NONNEG }
        }
    }
    if op == BOP_GT && lk == NK_PATH && rk == NK_LIT_INT && g_n_i0[rhs] >= 0 {
        let lidx = loc_find_sym(g_n_sym0[lhs])
        if lidx >= 0 {
            g_loc_flags[lidx] = g_loc_flags[lidx] | LF_NONNEG | LF_POS | LF_NONZERO
        }
    }
    if op == BOP_NE && lk == NK_PATH && rk == NK_LIT_INT && g_n_i0[rhs] == 0 {
        let lidx = loc_find_sym(g_n_sym0[lhs])
        if lidx >= 0 { g_loc_flags[lidx] = g_loc_flags[lidx] | LF_NONZERO }
    }
    if (op == BOP_LE || op == BOP_LT) && lk == NK_LIT_INT && g_n_i0[lhs] >= 0 && rk == NK_PATH {
        let ridx = loc_find_sym(g_n_sym0[rhs])
        if ridx >= 0 {
            var fl: i64 = g_loc_flags[ridx] | LF_NONNEG
            if op == BOP_LT || g_n_i0[lhs] > 0 { fl = fl | LF_POS | LF_NONZERO }
            g_loc_flags[ridx] = fl
        }
    }
}

fn apply_dbm_neg_guard(cond: i64) {
    if cond < 0 { return }
    let k: i64 = g_n_kind[cond]
    if k == NK_METHOD_CALL && ast_clen(cond) == 1 {
        let ms: i64 = g_n_sym0[cond]
        if ms == SYM_LIKELY || ms == SYM_UNLIKELY {
            apply_dbm_neg_guard(g_n_i0[ast_child(cond, 0)])
            return
        }
    }
    if k == NK_UNARY && g_n_i0[cond] == UOP_NOT {
        apply_dbm_guard(g_n_i1[cond])
        return
    }
    if k != NK_BINARY { return }
    let op: i64 = g_n_i0[cond]
    let lhs: i64 = g_n_i1[cond]
    let rhs: i64 = g_n_i2[cond]
    if op == BOP_OR {
        apply_dbm_neg_guard(lhs)
        apply_dbm_neg_guard(rhs)
        return
    }
    if lhs < 0 || rhs < 0 { return }
    let lk: i64 = g_n_kind[lhs]
    let rk: i64 = g_n_kind[rhs]
    if (op == BOP_GE || op == BOP_GT) && lk == NK_PATH {
        let lidx = loc_find_sym(g_n_sym0[lhs])
        if lidx >= 0 {
            let vid = expr_len_of_vec(rhs)
            if vid != 0 {
                if op == BOP_GE { dbm_record_lt_len_id(lidx, vid, 1) }
                else { dbm_add_len_of_id(lidx, vid) }
            }
        }
    }
    if (op == BOP_GT || op == BOP_GE) && lk == NK_BINARY && g_n_i0[lhs] == BOP_ADD {
        let bl: i64 = g_n_i1[lhs]
        let br: i64 = g_n_i2[lhs]
        if bl >= 0 && br >= 0 && g_n_kind[bl] == NK_PATH && g_n_kind[br] == NK_LIT_INT {
            var span_w: i64 = g_n_i0[br]
            if op == BOP_GE { span_w += 1 }
            if span_w >= 1 {
                let lidx = loc_find_sym(g_n_sym0[bl])
                if lidx >= 0 {
                    let vid = expr_len_of_vec(rhs)
                    if vid != 0 { dbm_record_lt_len_id(lidx, vid, span_w) }
                }
            }
        }
    }
    if (op == BOP_LT || op == BOP_LE) && lk == NK_PATH && rk == NK_LIT_INT && g_n_i0[rhs] >= 0 {
        let lidx = loc_find_sym(g_n_sym0[lhs])
        if lidx >= 0 {
            var fl: i64 = g_loc_flags[lidx] | LF_NONNEG
            if op == BOP_LE || g_n_i0[rhs] > 0 { fl = fl | LF_POS | LF_NONZERO }
            g_loc_flags[lidx] = fl
        }
    }
    if op == BOP_EQ && lk == NK_PATH && rk == NK_LIT_INT && g_n_i0[rhs] == 0 {
        let lidx = loc_find_sym(g_n_sym0[lhs])
        if lidx >= 0 { g_loc_flags[lidx] = g_loc_flags[lidx] | LF_NONZERO }
    }
}

fn expr_always_exits(e: i64) -> bool {
    if e < 0 { return false }
    let k: i64 = g_n_kind[e]
    if k == NK_RETURN || k == NK_BREAK || k == NK_CONTINUE || k == NK_THROW || k == NK_BECOME { return true }
    if k == NK_STMT_EXPR { return expr_always_exits(g_n_i0[e]) }
    if k == NK_BLOCK {
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n {
            if expr_always_exits(ast_child(e, i)) { return true }
            i += 1
        }
        return expr_always_exits(g_n_i0[e])
    }
    false
}

fn is_expr_nonneg(e: i64) -> bool {
    if e < 0 { return false }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT { return g_n_i0[e] >= 0 }
    if k == NK_PATH {
        let idx = loc_find_sym(g_n_sym0[e])
        if idx >= 0 { return (g_loc_flags[idx] & LF_NONNEG) != 0 }
        return false
    }
    if k == NK_METHOD_CALL && g_n_sym0[e] == SYM_LEN { return true }
    false
}

fn is_expr_nonzero(e: i64) -> bool {
    if e < 0 { return false }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT { return g_n_i0[e] != 0 }
    if k == NK_UNARY && g_n_i0[e] == UOP_NEG {
        let inner: i64 = g_n_i1[e]
        if inner >= 0 && g_n_kind[inner] == NK_LIT_INT { return g_n_i0[inner] != 0 }
    }
    if k == NK_PATH {
        let idx = loc_find_sym(g_n_sym0[e])
        if idx >= 0 { return (g_loc_flags[idx] & LF_NONZERO) != 0 }
    }
    false
}

fn try_prove_span(id: i64, base: i64, index: i64, width: i64) {
    if base < 0 || index < 0 || width <= 0 { return }
    var b: i64 = base
    if g_n_kind[b] == NK_UNARY && g_n_i0[b] == UOP_MUT { b = g_n_i1[b] }
    if b < 0 || g_n_kind[b] != NK_PATH { return }
    let vsym: i64 = g_n_sym0[b]
    let ik: i64 = g_n_kind[index]
    if ik == NK_PATH {
        let idx = loc_find_sym(g_n_sym0[index])
        if idx >= 0 {
            if (g_loc_flags[idx] & LF_NONNEG) != 0 && g_loc_headroom[idx] >= width && dbm_id_has(g_loc_lt_len[idx], vsym) {
                g_proved_bounds.insert(ast_span_key(id))
            }
        }
        return
    }
    if ik == NK_BINARY && g_n_i0[index] == BOP_ADD {
        let il: i64 = g_n_i1[index]
        let ir: i64 = g_n_i2[index]
        if il >= 0 && ir >= 0 && g_n_kind[il] == NK_PATH && g_n_kind[ir] == NK_LIT_INT && g_n_i0[ir] >= 0 {
            if g_n_i0[ir] > 0x7FFFFFFFFFFFFFFF - width { return }
            let need: i64 = g_n_i0[ir] + width
            let idx = loc_find_sym(g_n_sym0[il])
            if idx >= 0 {
                if (g_loc_flags[idx] & LF_NONNEG) != 0 && g_loc_headroom[idx] >= need && dbm_id_has(g_loc_lt_len[idx], vsym) {
                    g_proved_bounds.insert(ast_span_key(id))
                }
            }
        }
    }
}

@inline
fn try_prove_index(id: i64, base: i64, index: i64) {
    try_prove_span(id, base, index, 1)
}

// ---------------------------------------------------------------------------
// Static Precondition (`requires`) Verifier at Call Sites
// ---------------------------------------------------------------------------
fn chk_find_param_arg(psym: i64, fn_node: i64, call_e: i64, recv: i64) -> i64 {
    if fn_node < 0 || call_e < 0 || psym <= 0 { return -1 }
    let fcl = ast_clen(fn_node)
    let nargs = ast_clen(call_e)
    var p_idx: i64 = 0
    var has_self = false
    var i: i64 = 0
    while i < fcl {
        let ch = ast_child(fn_node, i)
        if g_n_kind[ch] == NK_PARAM {
            if p_idx == 0 && g_n_i2[ch] != 0 && recv >= 0 {
                has_self = true
                if g_n_sym0[ch] == psym { return recv }
            } else if g_n_sym0[ch] == psym {
                let ai = if has_self { p_idx - 1 } else { p_idx }
                if ai >= 0 && ai < nargs { return g_n_i0[ast_child(call_e, ai)] }
                return -1
            }
            p_idx += 1
        }
        i += 1
    }
    -1
}

fn chk_subst_req_expr(e: i64, fn_node: i64, call_e: i64, recv: i64) -> i64 {
    if e >= 0 && fn_node >= 0 && g_n_kind[e] == NK_PATH {
        let arg = chk_find_param_arg(g_n_sym0[e], fn_node, call_e, recv)
        if arg >= 0 { return arg }
    }
    e
}

fn chk_eval_req_int(e: i64, fn_node: i64, call_e: i64, recv: i64, depth: i64) -> i64 {
    g_chk_ce_ok = 0
    if e < 0 || depth > 24 { return 0 }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT || k == NK_LIT_CHAR || k == NK_LIT_BYTE || k == NK_LIT_BOOL {
        g_chk_ce_ok = 1
        return g_n_i0[e]
    }
    if k == NK_PATH {
        let sym: i64 = g_n_sym0[e]
        if fn_node >= 0 {
            let arg = chk_find_param_arg(sym, fn_node, call_e, recv)
            if arg >= 0 {
                return chk_eval_req_int(arg, -1, -1, -1, depth + 1)
            }
            // Callee-module constant reference
            let saved_mod = g_cur_mod
            g_cur_mod = g_n_mod[fn_node]
            let nid = mod_resolve_local_sym(g_cur_mod, sym)
            g_cur_mod = saved_mod
            if nid >= 0 && g_n_kind[nid] == NK_CONST {
                let s2 = g_cur_mod
                g_cur_mod = g_res_mod
                let v = chk_eval_req_int(g_n_i1[nid], -1, -1, -1, depth + 1)
                g_cur_mod = s2
                return v
            }
            return 0
        }
        let idx = loc_find_sym(sym)
        if idx >= 0 {
            if (g_loc_flags[idx] & LF_HAS_CONST) != 0 {
                g_chk_ce_ok = 1
                return g_loc_const[idx]
            }
            return 0
        }
        let nid = mod_resolve_local_sym(g_cur_mod, sym)
        if nid >= 0 && g_n_kind[nid] == NK_CONST {
            let saved_mod = g_cur_mod
            g_cur_mod = g_res_mod
            let v = chk_eval_req_int(g_n_i1[nid], -1, -1, -1, depth + 1)
            g_cur_mod = saved_mod
            return v
        }
        return 0
    }
    if k == NK_CAST {
        return chk_eval_req_int(g_n_i0[e], fn_node, call_e, recv, depth + 1)
    }
    if k == NK_COMPTIME {
        let inner: i64 = g_n_i0[e]
        if inner >= 0 && g_n_kind[inner] == NK_BLOCK && ast_clen(inner) == 0 {
            return chk_eval_req_int(g_n_i0[inner], fn_node, call_e, recv, depth + 1)
        }
        return chk_eval_req_int(inner, fn_node, call_e, recv, depth + 1)
    }
    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        let v = chk_eval_req_int(g_n_i1[e], fn_node, call_e, recv, depth + 1)
        if g_chk_ce_ok == 0 { return 0 }
        if op == UOP_NEG { return 0 - v }
        if op == UOP_BITNOT { return ~v }
        if op == UOP_NOT { return if v == 0 { 1 } else { 0 } }
        return v
    }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        let lv = chk_eval_req_int(g_n_i1[e], fn_node, call_e, recv, depth + 1)
        if g_chk_ce_ok == 0 { return 0 }
        let rv = chk_eval_req_int(g_n_i2[e], fn_node, call_e, recv, depth + 1)
        if g_chk_ce_ok == 0 { return 0 }
        if op == BOP_ADD { return lv + rv }
        if op == BOP_SUB { return lv - rv }
        if op == BOP_MUL { return lv * rv }
        if op == BOP_DIV {
            if rv == 0 { g_chk_ce_ok = 0; return 0 }
            return lv / rv
        }
        if op == BOP_MOD {
            if rv == 0 { g_chk_ce_ok = 0; return 0 }
            return lv % rv
        }
        if op == BOP_SHL { return lv << rv }
        if op == BOP_SHR { return lv >> rv }
        if op == BOP_BITAND { return lv & rv }
        if op == BOP_BITOR { return lv | rv }
        if op == BOP_BITXOR { return lv ^ rv }
        g_chk_ce_ok = 0
        return 0
    }
    0
}

fn chk_req_expr_flags(e: i64, depth: i64) -> i64 {
    if e < 0 || depth > 12 { return 0 }
    let cv = chk_eval_req_int(e, -1, -1, -1, depth)
    if g_chk_ce_ok != 0 {
        if cv > 0 { return LF_NONNEG | LF_POS | LF_NONZERO }
        if cv == 0 { return LF_NONNEG }
        return LF_NONZERO
    }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH {
        let idx = loc_find_sym(g_n_sym0[e])
        if idx >= 0 { return g_loc_flags[idx] & (LF_NONNEG | LF_POS | LF_NONZERO) }
        return 0
    }
    if k == NK_METHOD_CALL && g_n_sym0[e] == SYM_LEN {
        return LF_NONNEG
    }
    if k == NK_CAST {
        return chk_req_expr_flags(g_n_i0[e], depth + 1)
    }
    if k == NK_BINARY && g_n_i0[e] == BOP_ADD {
        let lf = chk_req_expr_flags(g_n_i1[e], depth + 1)
        let rf = chk_req_expr_flags(g_n_i2[e], depth + 1)
        if (lf & LF_NONNEG) != 0 && (rf & LF_POS) != 0 { return LF_NONNEG | LF_POS | LF_NONZERO }
        if (lf & LF_POS) != 0 && (rf & LF_NONNEG) != 0 { return LF_NONNEG | LF_POS | LF_NONZERO }
        if (lf & LF_NONNEG) != 0 && (rf & LF_NONNEG) != 0 { return LF_NONNEG }
    }
    0
}

fn chk_eval_precond(req: i64, fn_node: i64, call_e: i64, recv: i64) -> i64 {
    if req < 0 { return REQ_UNKNOWN }
    let k: i64 = g_n_kind[req]
    if k == NK_LIT_BOOL {
        return if g_n_i0[req] != 0 { REQ_PROVED } else { REQ_VIOLATED }
    }
    if k == NK_UNARY && g_n_i0[req] == UOP_NOT {
        let r = chk_eval_precond(g_n_i1[req], fn_node, call_e, recv)
        if r == REQ_PROVED { return REQ_VIOLATED }
        if r == REQ_VIOLATED { return REQ_PROVED }
        return REQ_UNKNOWN
    }
    if k != NK_BINARY { return REQ_UNKNOWN }
    let op: i64 = g_n_i0[req]
    let lhs: i64 = g_n_i1[req]
    let rhs: i64 = g_n_i2[req]
    if op == BOP_AND {
        let lv = chk_eval_precond(lhs, fn_node, call_e, recv)
        let rv = chk_eval_precond(rhs, fn_node, call_e, recv)
        if lv == REQ_VIOLATED || rv == REQ_VIOLATED { return REQ_VIOLATED }
        if lv == REQ_PROVED && rv == REQ_PROVED { return REQ_PROVED }
        return REQ_UNKNOWN
    }
    if op == BOP_OR {
        let lv = chk_eval_precond(lhs, fn_node, call_e, recv)
        let rv = chk_eval_precond(rhs, fn_node, call_e, recv)
        if lv == REQ_PROVED || rv == REQ_PROVED { return REQ_PROVED }
        if lv == REQ_VIOLATED && rv == REQ_VIOLATED { return REQ_VIOLATED }
        return REQ_UNKNOWN
    }
    if op < BOP_EQ || op > BOP_GE { return REQ_UNKNOWN }

    let lv = chk_eval_req_int(lhs, fn_node, call_e, recv, 0)
    let lok = g_chk_ce_ok
    let rv = chk_eval_req_int(rhs, fn_node, call_e, recv, 0)
    let rok = g_chk_ce_ok
    if lok != 0 && rok != 0 {
        var sat = false
        if op == BOP_EQ { sat = lv == rv }
        else if op == BOP_NE { sat = lv != rv }
        else if op == BOP_LT { sat = lv < rv }
        else if op == BOP_LE { sat = lv <= rv }
        else if op == BOP_GT { sat = lv > rv }
        else if op == BOP_GE { sat = lv >= rv }
        return if sat { REQ_PROVED } else { REQ_VIOLATED }
    }

    let sl = chk_subst_req_expr(lhs, fn_node, call_e, recv)
    let sr = chk_subst_req_expr(rhs, fn_node, call_e, recv)
    if sl >= 0 && sr >= 0 && g_n_kind[sl] == NK_PATH && g_n_kind[sr] == NK_PATH && g_n_sym0[sl] == g_n_sym0[sr] {
        if op == BOP_EQ || op == BOP_LE || op == BOP_GE { return REQ_PROVED }
        return REQ_VIOLATED
    }

    let lfl = if sl >= 0 && (sl != lhs || fn_node < 0) { chk_req_expr_flags(sl, 0) } else { 0 }
    let rfl = if sr >= 0 && (sr != rhs || fn_node < 0) { chk_req_expr_flags(sr, 0) } else { 0 }

    if rok != 0 {
        if rv == 0 {
            if op == BOP_NE && (lfl & LF_NONZERO) != 0 { return REQ_PROVED }
            if op == BOP_EQ && (lfl & LF_NONZERO) != 0 { return REQ_VIOLATED }
            if op == BOP_GE && (lfl & LF_NONNEG) != 0 { return REQ_PROVED }
            if op == BOP_GT && (lfl & LF_POS) != 0 { return REQ_PROVED }
            if op == BOP_LT && (lfl & LF_NONNEG) != 0 { return REQ_VIOLATED }
            if op == BOP_LE && (lfl & LF_POS) != 0 { return REQ_VIOLATED }
        } else if rv < 0 {
            if (op == BOP_GT || op == BOP_GE || op == BOP_NE) && (lfl & LF_NONNEG) != 0 { return REQ_PROVED }
            if (op == BOP_LT || op == BOP_LE || op == BOP_EQ) && (lfl & LF_NONNEG) != 0 { return REQ_VIOLATED }
        }
    }
    if lok != 0 {
        if lv == 0 {
            if op == BOP_NE && (rfl & LF_NONZERO) != 0 { return REQ_PROVED }
            if op == BOP_EQ && (rfl & LF_NONZERO) != 0 { return REQ_VIOLATED }
            if op == BOP_LE && (rfl & LF_NONNEG) != 0 { return REQ_PROVED }
            if op == BOP_LT && (rfl & LF_POS) != 0 { return REQ_PROVED }
            if op == BOP_GT && (rfl & LF_NONNEG) != 0 { return REQ_VIOLATED }
            if op == BOP_GE && (rfl & LF_POS) != 0 { return REQ_VIOLATED }
        } else if lv < 0 {
            if (op == BOP_LT || op == BOP_LE || op == BOP_NE) && (rfl & LF_NONNEG) != 0 { return REQ_PROVED }
            if (op == BOP_GT || op == BOP_GE || op == BOP_EQ) && (rfl & LF_NONNEG) != 0 { return REQ_VIOLATED }
        }
    }
    if (op == BOP_LT || op == BOP_LE) && sl >= 0 && g_n_kind[sl] == NK_PATH && sr >= 0 {
        let lidx = loc_find_sym(g_n_sym0[sl])
        if lidx >= 0 {
            let vid = expr_len_of_vec(sr)
            if vid != 0 {
                if dbm_id_has(g_loc_lt_len[lidx], vid) { return REQ_PROVED }
                if op == BOP_LE && dbm_id_has(g_loc_len_of[lidx], vid) { return REQ_PROVED }
            }
        }
    }
    REQ_UNKNOWN
}

fn check_call_preconds(fn_node: i64, call_e: i64, recv: i64, callee_label: str) {
    if fn_node < 0 { return }
    g_req_called_fns.insert(fn_node)
    let fcl = ast_clen(fn_node)
    var ci: i64 = 0
    while ci < fcl {
        let ch = ast_child(fn_node, ci)
        if g_n_kind[ch] == NK_CLAUSE_REQ {
            let res = chk_eval_precond(g_n_i0[ch], fn_node, call_e, recv)
            if res == REQ_PROVED {
                g_proved_preconds += 1
            } else if res == REQ_VIOLATED {
                g_req_unproved_fns.insert(fn_node)
                diag_error(
                    "precondition_violated",
                    str.concat("call to `", str.concat(callee_label, "` violates `requires` precondition")),
                    g_n_start[call_e], g_n_end[call_e],
                    "ensure arguments satisfy the function's `requires` clause"
                )
            } else {
                g_req_unproved_fns.insert(fn_node)
            }
        }
        ci += 1
    }
}

// ---------------------------------------------------------------------------
// Statement & Expression Checking (Single-Pass Bottom-Up Type Propagation!)
// ---------------------------------------------------------------------------
fn check_block_with_void(blk: i64, discard_tail: bool) -> i64 {
    g_chk_last_tn = 0
    if blk < 0 { return TY_ANY }
    let mark = g_loc_flags.len()
    let n = ast_clen(blk)
    var i: i64 = 0
    while i < n {
        check_stmt(ast_child(blk, i))
        i += 1
    }
    var tail_ty: i64 = TY_ANY
    var tail_tn: i64 = 0
    let tail: i64 = g_n_i0[blk]
    if tail >= 0 {
        tail_ty = check_expr(tail, discard_tail)
        tail_tn = g_chk_last_tn
    }
    loc_truncate(mark)
    g_cur_fn_body = -1
    g_loop_starts.clear()
    g_chk_last_tn = tail_tn
    tail_ty
}

@inline
fn check_block(blk: i64) -> i64 {
    check_block_with_void(blk, false)
}

fn check_stmt(st_id: i64) {
    if st_id < 0 { return }
    let k: i64 = g_n_kind[st_id]
    if k == NK_STMT_EXPR {
        let _ = check_expr(g_n_i0[st_id], true)
        return
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        let init_e: i64 = g_n_i1[st_id]
        var init_ty: i64 = TY_ANY
        var init_tn: i64 = 0
        if init_e >= 0 {
            init_ty = check_expr(init_e, false)
            init_tn = g_chk_last_tn
        }

        let bsym: i64 = g_n_sym0[st_id]
        let is_ref: i64 = g_n_i2[st_id]
        let ty_node: i64 = g_n_i0[st_id]
        if ty_node >= 0 { check_type_node(ty_node) }
        var fl: i64 = 0
        if k == NK_STMT_VAR { fl = fl | LF_MUT }
        if is_ref != 0 { fl = fl | LF_REF }

        var prov: i64 = 0
        var len_of: i64 = 0
        var cval: i64 = 0
        if init_e >= 0 {
            if is_expr_nonneg(init_e) { fl = fl | LF_NONNEG }
            if is_expr_nonzero(init_e) { fl = fl | LF_NONZERO }
            if g_n_kind[init_e] == NK_LIT_INT {
                cval = g_n_i0[init_e]
                fl = fl | LF_HAS_CONST
                if cval > 0 { fl = fl | LF_POS }
            }
            len_of = expr_len_of_vec(init_e)
            if is_ref != 0 || (ty_node >= 0 && g_n_kind[ty_node] == NK_TY_REF) {
                check_active_borrows(init_e, k == NK_STMT_LET, g_n_start[st_id], g_n_end[st_id])
                let rsym = root_place_sym(init_e)
                if rsym > 0 {
                    let ridx = loc_find_sym(rsym)
                    if ridx >= 0 {
                        if (g_loc_flags[ridx] & LF_REF) != 0 && g_loc_prov[ridx] > 0 {
                            prov = g_loc_prov[ridx]
                        } else if (g_loc_flags[ridx] & LF_PARAM) == 0 {
                            prov = rsym
                        }
                    }
                }
            }
        }
        if ty_node >= 0 && g_n_kind[ty_node] == NK_TY_REFINED {
            g_proved_refines += 1
        }
        let decl_ty = chk_ty_from_type_node(ty_node)
        if decl_ty != TY_ANY && init_ty != TY_ANY && decl_ty != init_ty {
            diag_error(
                "type_mismatch",
                str.concat("type mismatch: expected `", str.concat(chk_ty_label(decl_ty), str.concat("`, found `", str.concat(chk_ty_label(init_ty), "`")))),
                g_n_start[st_id], g_n_end[st_id],
                ""
            )
        }
        let final_ty = if decl_ty != TY_ANY { decl_ty } else { init_ty }
        var final_tn = chk_tname_from_type_node(ty_node)
        if final_tn == 0 { final_tn = init_tn }
        if final_tn == 0 && init_e >= 0 && g_n_kind[init_e] == NK_METHOD_CALL && chk_is_vec_init(init_e) { final_tn = SYM_VEC }
        let pat_node: i64 = g_n_i3[st_id]
        if pat_node >= 0 && g_n_kind[pat_node] == NK_PAT_TUPLE {
            bind_pattern_locals(pat_node)
        } else if bsym > 0 {
            loc_push_ty(bsym, fl, prov, 0, len_of, cval, final_ty, final_tn)
            if final_tn == SYM_VEC {
                let vidx = g_loc_flags.len() - 1
                var ve_ty = chk_vec_elem_ty_from_type(ty_node)
                if ve_ty == TY_ANY { ve_ty = chk_vec_elem_ty_from_init(init_e) }
                g_loc_velem[vidx] = ve_ty
                if ve_ty != TY_ANY { g_chk_fn_has_velem = 1 }
                else if ty_node < 0 { g_loc_stmt_id[vidx] = st_id }
            }
            if (fl & LF_REF) != 0 && init_e >= 0 {
                let lidx = g_loc_flags.len() - 1
                let bprojs = collect_ref_borrow_projs(init_e)
                let de: i64 = g_n_end[st_id]
                let lu = find_last_use_after(g_cur_fn_body, bsym, de)
                g_loc_borrow[lidx] = bprojs
                g_loc_decl_end[lidx] = de
                g_loc_last_use[lidx] = lu
            }
        }
        return
    }
    if k == NK_STMT_DEFER {
        let _ = check_expr(g_n_i0[st_id], true)
        return
    }
    if k == NK_STMT_CHECK {
        let cond: i64 = g_n_i0[st_id]
        let else_e: i64 = g_n_i1[st_id]
        let _ = check_expr(cond, false)
        let _ = check_expr(else_e, false)
        apply_dbm_guard(cond)
        return
    }
    if k == NK_STMT_ASSERT {
        let cond: i64 = g_n_i0[st_id]
        let _ = check_expr(cond, false)
        let msg: i64 = g_n_i1[st_id]
        if msg >= 0 { let _ = check_expr(msg, false) }
        apply_dbm_guard(cond)
        return
    }
}

fn check_view_node(vn: i64, is_html: bool) {
    if vn < 0 { return }
    let k: i64 = g_n_kind[vn]
    if k == NK_VNODE_ELEM {
        let nattr: i64 = g_n_i0[vn]
        let total = ast_clen(vn)
        if is_html && total > nattr {
            let tag = ast_str0(vn)
            if is_void_html_tag(tag) {
                diag_error(
                    "void_html_children",
                    str.concat("HTML void element `<", str.concat(tag, ">` cannot have child nodes")),
                    g_n_start[vn], g_n_end[vn],
                    "remove the `{ ... }` body on void elements"
                )
            }
        }
        var i: i64 = 0
        while i < nattr {
            let attr = ast_child(vn, i)
            let av: i64 = g_n_i0[attr]
            if av >= 0 { let _ = check_expr(av, false) }
            i += 1
        }
        while i < total {
            check_view_node(ast_child(vn, i), is_html)
            i += 1
        }
        return
    }
    if k == NK_VNODE_TEXT || k == NK_VNODE_RAW || k == NK_VNODE_COMP || k == NK_VNODE_CODE {
        let _ = check_expr(g_n_i0[vn], false)
        return
    }
    if k == NK_VNODE_IF {
        let _ = check_expr(g_n_i0[vn], false)
        let total = ast_clen(vn)
        var i: i64 = 0
        while i < total {
            check_view_node(ast_child(vn, i), is_html)
            i += 1
        }
        return
    }
    if k == NK_VNODE_FOR {
        let _ = check_expr(g_n_i0[vn], false)
        let mark = g_loc_flags.len()
        loc_push(g_n_sym0[vn], LF_NONNEG, 0, 0, 0, 0)
        let total = ast_clen(vn)
        var i: i64 = 0
        while i < total {
            check_view_node(ast_child(vn, i), is_html)
            i += 1
        }
        loc_truncate(mark)
        return
    }
    if k == NK_VNODE_STMT {
        check_stmt(g_n_i0[vn])
        return
    }
}

fn check_effect_requirement(eff_sym: i64, who: str, st: i64, en: i64) {
    if !has_effect_in_scope(eff_sym) {
        let eff = sym_str(eff_sym)
        diag_error(
            "unhandled_effect",
            str.concat("calling `", str.concat(who, str.concat("` requires effect `", str.concat(eff, "`, which is not in scope")))),
            st, en,
            str.concat("add `with ", str.concat(eff, "` to this function or handle it in a `with ... { ... }` block"))
        )
    }
}

fn check_builtin_effect_call_sym(rsym: i64, msym: i64, st: i64, en: i64) {
    if rsym == SYM_FS {
        if msym == CS_FS_READ_TEXT || msym == CS_FS_READ_BYTES {
            check_effect_requirement(CS_FS_READ, str.concat("fs.", sym_str(msym)), st, en)
        } else if msym == CS_FS_WRITE_TEXT || msym == CS_FS_WRITE_BYTES {
            check_effect_requirement(CS_FS_WRITE, str.concat("fs.", sym_str(msym)), st, en)
        }
    } else if rsym == CS_CLOCK && msym == CS_CLOCK_NOW {
        check_effect_requirement(CS_CLOCK, "Clock.now", st, en)
    } else if (msym == CS_NET_GET || msym == CS_NET_POST) && str.eq(sym_str(rsym), "net") {
        check_effect_requirement(CS_NET_HTTP, str.concat("net.", sym_str(msym)), st, en)
    }
}

fn check_expr(e: i64, discarded: bool) -> i64 {
    g_chk_last_tn = 0
    if e < 0 { return TY_ANY }
    let k: i64 = g_n_kind[e]

    // Fast literal returns (no recursion, no allocations!)
    if k == NK_LIT_INT || k == NK_LIT_CHAR || k == NK_LIT_BYTE { return TY_INT }
    if k == NK_LIT_STR || k == NK_LIT_CSTR { return TY_STR }
    if k == NK_LIT_BOOL { return TY_BOOL }
    if k == NK_LIT_FLOAT { return TY_FLOAT }
    if k == NK_LIT_BSTR { return TY_NAMED }

    if k == NK_PATH {
        let nsym: i64 = g_n_sym0[e]
        let idx = loc_find_sym(nsym)
        if idx >= 0 {
            if (g_loc_flags[idx] & LF_MOVED) != 0 {
                diag_error("use_after_move", str.concat("use of moved value `", str.concat(sym_str(nsym), "`")), g_n_start[e], g_n_end[e], "")
            }
            g_chk_last_tn = g_loc_tname[idx]
            return g_loc_ty[idx]
        }
        let sym = mod_resolve_local_sym(g_cur_mod, nsym)
        if sym >= 0 {
            let sk: i64 = g_n_kind[sym]
            if sk == NK_FN {
                if (g_n_i0[sym] & FN_HAS_REQ) != 0 { g_req_unproved_fns.insert(sym) }
                return TY_FN
            }
            if sk == NK_CONST || sk == NK_STATIC {
                return g_global_ty.get_or((g_res_mod << 32) | (g_res_sym & 0xFFFFFFFF), TY_ANY)
            }
            return TY_ANY
        }
        if mod_resolve_alias_sym(g_cur_mod, nsym) >= 0 { return TY_ANY }
        if mod_resolve_variant_sym(g_cur_mod, nsym) >= 0 { return TY_ANY }
        let nfl = sym_flags(nsym)
        if (nfl & SYMF_STD_INTRINSIC) != 0 && chk_is_std_mod(g_cur_mod) { return TY_ANY }
        if (nfl & SYMF_BUILTIN_NS) != 0 { return TY_ANY }
        var hint: str = "declare it locally or import it with `use`"
        if (nfl & SYMF_MOD_OWNED_RT) != 0 {
            hint = "import it from its `std.*` module with `use`"
        }
        diag_error(
            "undefined_name",
            str.concat("undefined identifier `", str.concat(sym_str(nsym), "`")),
            g_n_start[e], g_n_end[e],
            hint
        )
        return TY_ANY
    }

    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        let lhs: i64 = g_n_i1[e]
        let rhs: i64 = g_n_i2[e]
        let lt = check_expr(lhs, false)
        let ltn = g_chk_last_tn
        var rt: i64 = TY_ANY
        var rtn: i64 = 0
        if op == BOP_AND && cond_can_narrow_or_bind(lhs) {
            let nloc = g_loc_flags.len()
            let smark = g_snap_fl.len()
            var si: i64 = 0
            while si < nloc {
                g_snap_fl.push(g_loc_flags[si])
                g_snap_lt.push(g_loc_lt_len[si])
                g_snap_hr.push(g_loc_headroom[si])
                g_snap_lo.push(g_loc_len_of[si])
                si += 1
            }
            apply_dbm_guard(lhs)
            bind_condition_locals(lhs)
            rt = check_expr(rhs, false)
            rtn = g_chk_last_tn
            loc_truncate(nloc)
            si = 0
            while si < nloc {
                let sidx = smark + si
                g_loc_flags[si] = g_snap_fl[sidx]
                g_loc_lt_len[si] = g_snap_lt[sidx]
                g_loc_headroom[si] = g_snap_hr[sidx]
                g_loc_len_of[si] = g_snap_lo[sidx]
                si += 1
            }
            g_snap_fl.set_len(smark)
            g_snap_lt.set_len(smark)
            g_snap_hr.set_len(smark)
            g_snap_lo.set_len(smark)
        } else {
            rt = check_expr(rhs, false)
            rtn = g_chk_last_tn
        }
        if op == BOP_ADD {
            if lt != TY_ANY && rt != TY_ANY && lt != TY_SIMD && rt != TY_SIMD {
                let both_str = lt == TY_STR && rt == TY_STR
                let both_num = (lt == TY_INT || lt == TY_FLOAT) && (rt == TY_INT || rt == TY_FLOAT)
                if !both_str && !both_num {
                    diag_error("type_mismatch", str.concat("cannot apply `+` to `", str.concat(chk_ty_label(lt), str.concat("` and `", str.concat(chk_ty_label(rt), "`")))), g_n_start[e], g_n_end[e], "")
                }
            }
        } else if op == BOP_SUB || op == BOP_MUL || op == BOP_DIV || op == BOP_MOD {
            if lt != TY_SIMD && rt != TY_SIMD &&
                ((lt != TY_ANY && lt != TY_INT && lt != TY_FLOAT) || (rt != TY_ANY && rt != TY_INT && rt != TY_FLOAT))
            {
                diag_error("type_mismatch", str.concat("arithmetic operator requires numeric operands, found `", str.concat(chk_ty_label(lt), str.concat("` and `", str.concat(chk_ty_label(rt), "`")))), g_n_start[e], g_n_end[e], "")
            }
            if (op == BOP_DIV || op == BOP_MOD) && is_expr_nonzero(rhs) {
                g_proved_div0.insert(ast_span_key(e))
            }
        }
        if op == BOP_COALESCE {
            g_chk_last_tn = if (sym_flags(ltn) & SYMF_SIMD) != 0 { ltn } else { rtn }
            return lt
        }
        if op >= BOP_EQ && op <= BOP_OR {
            g_chk_last_tn = 0
            return TY_BOOL
        }
        g_chk_last_tn = if (sym_flags(ltn) & SYMF_SIMD) != 0 { ltn } else { rtn }
        if lt == TY_SIMD || rt == TY_SIMD { return TY_SIMD }
        if op == BOP_ADD && lt == TY_STR && rt == TY_STR { return TY_STR }
        if lt == TY_FLOAT || rt == TY_FLOAT { return TY_FLOAT }
        if lt == TY_INT && rt == TY_INT { return TY_INT }
        return TY_ANY
    }

    if k == NK_INDEX {
        let base: i64 = g_n_i0[e]
        let idx_e: i64 = g_n_i1[e]
        if base >= 0 && g_n_kind[base] == NK_PATH && g_n_sym0[base] == SYM_VEC && loc_find_sym(SYM_VEC) < 0 {
            if idx_e >= 0 && g_n_kind[idx_e] >= NK_TY_PATH && g_n_kind[idx_e] <= NK_TY_REFINED {
                check_type_node(idx_e)
                return TY_ANY
            }
            if idx_e >= 0 && g_n_kind[idx_e] == NK_PATH && (sym_flags(g_n_sym0[idx_e]) & SYMF_PRIM_ANY) != 0 {
                return TY_ANY
            }
            let _ = check_expr(idx_e, false)
            return TY_ANY
        }
        let _ = check_expr(base, false)
        let _ = check_expr(idx_e, false)
        try_prove_index(e, base, idx_e)
        g_chk_last_tn = 0
        if g_chk_fn_has_velem != 0 && base >= 0 && g_n_kind[base] == NK_PATH {
            let bi = loc_find_sym(g_n_sym0[base])
            if bi >= 0 && g_loc_velem[bi] != TY_ANY { return g_loc_velem[bi] }
        }
        return TY_ANY
    }

    if k == NK_ASSIGN {
        let target: i64 = g_n_i1[e]
        let val: i64 = g_n_i2[e]
        let aop: i64 = g_n_i0[e]
        let vt = check_expr(val, false)
        check_place_mutable(target, g_n_start[target], g_n_end[target])
        check_active_borrows(target, false, g_n_start[target], g_n_end[target])
        if target >= 0 && g_n_kind[target] == NK_PATH {
            let vsym: i64 = g_n_sym0[target]
            let idx = loc_find_sym(vsym)
            if idx >= 0 {
                let tt: i64 = g_loc_ty[idx]
                if aop == AOP_ADD && vt != TY_ANY && tt != TY_ANY && (tt == TY_STR) != (vt == TY_STR) {
                    diag_error("type_mismatch", "string addition requires two string operands", g_n_start[e], g_n_end[e], "")
                }
                if aop == AOP_ASSIGN && tt != TY_ANY && vt != TY_ANY && tt != vt {
                    diag_error(
                        "type_mismatch",
                        str.concat("cannot assign `", str.concat(chk_ty_label(vt), str.concat("` to variable of type `", str.concat(chk_ty_label(tt), "`")))),
                        g_n_start[e], g_n_end[e], ""
                    )
                }
                if aop == AOP_ASSIGN {
                    var fl: i64 = g_loc_flags[idx] & ~(LF_MOVED | LF_DBM_MASK)
                    if is_expr_nonneg(val) { fl = fl | LF_NONNEG }
                    if is_expr_nonzero(val) { fl = fl | LF_NONZERO }
                    if g_n_kind[val] == NK_LIT_INT {
                        let cv: i64 = g_n_i0[val]
                        fl = fl | LF_HAS_CONST
                        g_loc_const[idx] = cv
                        if cv > 0 { fl = fl | LF_POS }
                    }
                    g_loc_flags[idx] = fl
                    g_loc_lt_len[idx] = 0
                    g_loc_headroom[idx] = 0
                    g_loc_len_of[idx] = expr_len_of_vec(val)
                    dbm_invalidate_vec_len(vsym)
                } else if aop == AOP_ADD {
                    var fl: i64 = g_loc_flags[idx] & ~(LF_NONZERO | LF_POS | LF_HAS_CONST)
                    if !is_expr_nonneg(val) { fl = fl & ~LF_NONNEG }
                    g_loc_flags[idx] = fl
                    g_loc_lt_len[idx] = 0
                    g_loc_headroom[idx] = 0
                    g_loc_len_of[idx] = 0
                } else {
                    g_loc_flags[idx] = g_loc_flags[idx] & ~LF_DBM_MASK
                    g_loc_lt_len[idx] = 0
                    g_loc_headroom[idx] = 0
                    g_loc_len_of[idx] = 0
                }
                dbm_invalidate_borrowed_targets(idx)
            } else if aop == AOP_ADD && vt != TY_ANY {
                let tt = chk_infer_expr_ty(target)
                if tt != TY_ANY && (tt == TY_STR) != (vt == TY_STR) {
                    diag_error("type_mismatch", "string addition requires two string operands", g_n_start[e], g_n_end[e], "")
                }
            }
        } else {
            let tt = check_expr(target, false)
            if aop == AOP_ADD && vt != TY_ANY && tt != TY_ANY && (tt == TY_STR) != (vt == TY_STR) {
                diag_error("type_mismatch", "string addition requires two string operands", g_n_start[e], g_n_end[e], "")
            }
            if target >= 0 && g_n_kind[target] == NK_FIELD_ACCESS && aop == AOP_ASSIGN {
                if tt != TY_ANY && vt != TY_ANY && tt != vt {
                    diag_error(
                        "type_mismatch",
                        str.concat("cannot assign `", str.concat(chk_ty_label(vt), str.concat("` to field `", str.concat(sym_str(g_n_sym0[target]), str.concat("` of type `", str.concat(chk_ty_label(tt), "`")))))),
                        g_n_start[e], g_n_end[e], ""
                    )
                }
            }
        }
        g_chk_last_tn = 0
        return TY_ANY
    }

    if k == NK_CALL {
        let callee: i64 = g_n_i0[e]
        let nargs = ast_clen(e)
        var fn_node: i64 = -1
        var csym: i64 = 0
        var is_known_callable = false
        if callee >= 0 && g_n_kind[callee] == NK_PATH {
            csym = g_n_sym0[callee]
            if csym == SYM_SIZEOF || csym == SYM_ALIGNOF {
                if nargs >= 1 {
                    let a0: i64 = g_n_i0[ast_child(e, 0)]
                    if a0 >= 0 && g_n_kind[a0] == NK_PATH && (sym_flags(g_n_sym0[a0]) & (SYMF_PRIM_ANY | SYMF_SIMD)) != 0 {
                        g_chk_last_tn = 0
                        return TY_INT
                    }
                    let _ = check_expr(a0, false)
                }
                g_chk_last_tn = 0
                return TY_INT
            }
            if csym == SYM_PRINTLN || csym == SYM_PRINT || csym == SYM_EPRINTLN || csym == SYM_EPRINT {
                is_known_callable = true
            } else if loc_find_sym(csym) >= 0 {
                is_known_callable = true
                let _ = check_expr(callee, false)
            } else {
                let sym = mod_resolve_local_sym(g_cur_mod, csym)
                if sym >= 0 {
                    is_known_callable = true
                    if g_n_kind[sym] == NK_FN { fn_node = sym }
                } else if mod_resolve_variant_sym(g_cur_mod, csym) >= 0 {
                    is_known_callable = true
                }
            }
            if !is_known_callable {
                diag_error(
                    "undefined_function",
                    str.concat("undefined function `", str.concat(sym_str(csym), "`")),
                    g_n_start[e], g_n_end[e],
                    "define it or import it with `use`"
                )
            }
        } else {
            let _ = check_expr(callee, false)
        }

        if fn_node >= 0 {
            var expected_params: i64 = 0
            var pi: i64 = 0
            let fcl = ast_clen(fn_node)
            while pi < fcl {
                if g_n_kind[ast_child(fn_node, pi)] == NK_PARAM { expected_params += 1 }
                pi += 1
            }
            if nargs != expected_params {
                diag_error(
                    "arity_mismatch",
                    str.concat("function `", str.concat(sym_str(csym), str.concat("` expects ", str.concat(str.from_i64(expected_params), str.concat(" argument(s), got ", str.from_i64(nargs)))))),
                    g_n_start[e], g_n_end[e], ""
                )
            }
        }

        let mproj_mark: i64 = g_call_mproj_stk.len()
        var fcl_cached: i64 = if fn_node >= 0 { ast_clen(fn_node) } else { 0 }
        var p_cursor: i64 = 0
        var p_idx: i64 = 0
        var i: i64 = 0
        while i < nargs {
            let arg = ast_child(e, i)
            let aval: i64 = g_n_i0[arg]
            var amode: i64 = g_n_i1[arg]
            var param_ty: i64 = TY_ANY
            if fn_node >= 0 {
                while p_cursor < fcl_cached {
                    let ch = ast_child(fn_node, p_cursor)
                    p_cursor += 1
                    if g_n_kind[ch] == NK_PARAM {
                        if p_idx == i {
                            let pm: i64 = g_n_i0[ch]
                            if pm != PM_READ { amode = pm }
                            param_ty = chk_ty_from_type_node(g_n_i1[ch])
                            p_idx += 1
                            break
                        }
                        p_idx += 1
                    }
                }
            }
            let aty = check_expr(aval, false)
            if param_ty != TY_ANY && aty != TY_ANY && param_ty != aty {
                diag_error(
                    "type_mismatch",
                    str.concat("argument type mismatch for `", str.concat(sym_str(csym), str.concat("`: expected `", str.concat(chk_ty_label(param_ty), str.concat("`, found `", str.concat(chk_ty_label(aty), "`")))))),
                    g_n_start[aval], g_n_end[aval], ""
                )
            }
            if amode == PM_MUT {
                check_place_mutable(aval, g_n_start[aval], g_n_end[aval])
                check_active_borrows(aval, false, g_n_start[aval], g_n_end[aval])
                dbm_invalidate_var(root_place_sym(aval))
                let proj = place_proj_key(aval)
                if str.len(proj) > 0 {
                    let psym = sym_intern_str(proj)
                    var j: i64 = mproj_mark
                    let mlen = g_call_mproj_stk.len()
                    while j < mlen {
                        let prev_psym = g_call_mproj_stk[j]
                        if prev_psym == psym || places_overlap(sym_str(prev_psym), proj) {
                            diag_error(
                                "conflicting_mut_borrow",
                                str.concat("cannot mutably borrow `", str.concat(proj, "` more than once at a time")),
                                g_n_start[aval], g_n_end[aval],
                                "use disjoint struct fields or separate statements"
                            )
                        }
                        j += 1
                    }
                    g_call_mproj_stk.push(psym)
                }
            } else if amode == PM_TAKE {
                check_active_borrows(aval, false, g_n_start[aval], g_n_end[aval])
                dbm_invalidate_var(root_place_sym(aval))
                mark_moved(aval, g_n_start[aval], g_n_end[aval])
            }
            i += 1
        }
        if g_call_mproj_stk.len() > mproj_mark { g_call_mproj_stk.set_len(mproj_mark) }

        if fn_node >= 0 {
            let fflags: i64 = g_n_i0[fn_node]
            if discarded && (fflags & FN_MUST) != 0 {
                diag_error(
                    "unused_must",
                    str.concat("unused `must` return value from `", str.concat(sym_str(csym), "`")),
                    g_n_start[e], g_n_end[e],
                    "bind, return, or handle the returned value"
                )
            }
            var ci: i64 = p_cursor
            while ci < fcl_cached {
                let ch = ast_child(fn_node, ci)
                let ck: i64 = g_n_kind[ch]
                if ck == NK_CLAUSE_EFF {
                    check_effect_requirement(g_n_sym0[ch], sym_str(csym), g_n_start[e], g_n_end[e])
                }
                ci += 1
            }
            if (g_n_i0[fn_node] & FN_HAS_REQ) != 0 {
                check_call_preconds(fn_node, e, -1, sym_str(csym))
            }
            g_chk_last_tn = chk_tname_from_type_node(g_n_i1[fn_node])
            return chk_ty_from_type_node(g_n_i1[fn_node])
        }
        g_chk_last_tn = 0
        return TY_ANY
    }

    if k == NK_METHOD_CALL {
        let recv: i64 = g_n_i0[e]
        let msym: i64 = g_n_sym0[e]
        let nargs = ast_clen(e)

        // First-class typed `@server fn` RPC call
        if msym == SYM_RPC || msym == SYM_RPC_WITH_STATUS {
            var sfn: i64 = -1
            if recv >= 0 && g_n_kind[recv] == NK_PATH {
                let rsym: i64 = g_n_sym0[recv]
                if loc_find_sym(rsym) < 0 {
                    let sym = mod_resolve_local_sym(g_cur_mod, rsym)
                    if sym >= 0 && g_n_kind[sym] == NK_FN { sfn = sym }
                }
            } else if recv >= 0 && g_n_kind[recv] == NK_FIELD_ACCESS {
                let base: i64 = g_n_i0[recv]
                let fsym: i64 = g_n_sym0[recv]
                if base >= 0 && g_n_kind[base] == NK_PATH && loc_find_sym(g_n_sym0[base]) < 0 {
                    let tmod = mod_resolve_alias_sym(g_cur_mod, g_n_sym0[base])
                    if tmod >= 0 {
                        let sym = mod_resolve_member_sym(tmod, fsym)
                        if sym >= 0 && g_n_kind[sym] == NK_FN {
                            if tmod != g_cur_mod && g_res_pub == 0 {
                                diag_error("private_item", str.concat("item `", str.concat(sym_str(fsym), "` is private")), g_n_start[e], g_n_end[e], "mark it `pub`")
                            }
                            sfn = sym
                        }
                    }
                }
            }
            if sfn >= 0 {
                let sname = sym_str(g_n_sym0[sfn])
                if (g_n_i0[sfn] & FN_SERVER) == 0 {
                    diag_error(
                        "not_server_fn",
                        str.concat("function `", str.concat(sname, "` is not a `@server` function and cannot be called via `.rpc(...)`")),
                        g_n_start[e], g_n_end[e],
                        "annotate the function with `@server`"
                    )
                }
                var expected_params: i64 = 0
                var pi: i64 = 0
                let fcl = ast_clen(sfn)
                while pi < fcl {
                    if g_n_kind[ast_child(sfn, pi)] == NK_PARAM { expected_params += 1 }
                    pi += 1
                }
                let ret_ty = chk_ty_from_type_node(g_n_i1[sfn])
                let allow_no_cb = msym == SYM_RPC && g_n_i1[sfn] < 0
                if nargs != expected_params + 1 && !(allow_no_cb && nargs == expected_params) {
                    diag_error(
                        "arity_mismatch",
                        str.concat("RPC call `", str.concat(sname, str.concat(".", str.concat(sym_str(msym), str.concat("` expects ", str.concat(str.from_i64(expected_params), str.concat(" argument(s) plus a callback closure, got ", str.from_i64(nargs)))))))),
                        g_n_start[e], g_n_end[e], ""
                    )
                }
                var ai: i64 = 0
                while ai < nargs {
                    let arg = ast_child(e, ai)
                    let aval: i64 = g_n_i0[arg]
                    if ai < expected_params {
                        var pcnt: i64 = 0
                        var pty: i64 = TY_ANY
                        var pj: i64 = 0
                        while pj < fcl {
                            let ch = ast_child(sfn, pj)
                            if g_n_kind[ch] == NK_PARAM {
                                if pcnt == ai { pty = chk_ty_from_type_node(g_n_i1[ch]); break }
                                pcnt += 1
                            }
                            pj += 1
                        }
                        let aty = check_expr(aval, false)
                        if pty != TY_ANY && aty != TY_ANY && pty != aty {
                            diag_error(
                                "type_mismatch",
                                str.concat("RPC argument type mismatch for `", str.concat(sname, str.concat("`: expected `", str.concat(chk_ty_label(pty), str.concat("`, found `", str.concat(chk_ty_label(aty), "`")))))),
                                g_n_start[aval], g_n_end[aval], ""
                            )
                        }
                    } else {
                        let sh0 = g_chk_cl_hint_p0
                        let sh1 = g_chk_cl_hint_p1
                        if msym == SYM_RPC_WITH_STATUS {
                            g_chk_cl_hint_p0 = TY_INT
                            g_chk_cl_hint_p1 = ret_ty
                        } else {
                            g_chk_cl_hint_p0 = ret_ty
                            g_chk_cl_hint_p1 = TY_ANY
                        }
                        let _ = check_expr(aval, false)
                        g_chk_cl_hint_p0 = sh0
                        g_chk_cl_hint_p1 = sh1
                    }
                    ai += 1
                }
                g_chk_last_tn = 0
                return TY_ANY
            }
        }

        let recv_ty = check_expr(recv, false)
        let r_tn = g_chk_last_tn
        var mod_fn_node: i64 = -1
        var is_mod_call = false
        var recv_is_path = recv >= 0 && g_n_kind[recv] == NK_PATH
        var recv_sym: i64 = if recv_is_path { g_n_sym0[recv] } else { 0 }

        if recv_is_path && loc_find_sym(recv_sym) < 0 {
            let tmod = mod_resolve_alias_sym(g_cur_mod, recv_sym)
            if tmod >= 0 {
                is_mod_call = true
                let sym = mod_resolve_member_sym(tmod, msym)
                if sym < 0 {
                    diag_error(
                        "unknown_module_item",
                        str.concat("module `", str.concat(g_mod_key.get(tmod), str.concat("` has no item `", str.concat(sym_str(msym), "`")))),
                        g_n_start[e], g_n_end[e], ""
                    )
                } else if tmod != g_cur_mod && g_res_pub == 0 {
                    diag_error(
                        "private_item",
                        str.concat("item `", str.concat(sym_str(msym), str.concat("` in module `", str.concat(g_mod_key.get(tmod), "` is private")))),
                        g_n_start[e], g_n_end[e], "mark it `pub` to access from another module"
                    )
                } else if g_n_kind[sym] == NK_FN {
                    mod_fn_node = sym
                }
            } else {
                check_builtin_effect_call_sym(recv_sym, msym, g_n_start[e], g_n_end[e])
                if g_eff_map.contains(recv_sym) {
                    check_effect_requirement(recv_sym, str.concat(sym_str(recv_sym), str.concat(".", sym_str(msym))), g_n_start[e], g_n_end[e])
                }
            }
        }
        if msym == SYM_BYTE_AT {
            if is_mod_call && nargs == 2 && mod_fn_node >= 0 && g_n_mod[mod_fn_node] == g_chk_mod_std_str {
                try_prove_index(e, g_n_i0[ast_child(e, 0)], g_n_i0[ast_child(e, 1)])
            } else if !is_mod_call && nargs == 1 && recv_ty == TY_STR {
                try_prove_index(e, recv, g_n_i0[ast_child(e, 0)])
            }
        }
        if recv_is_path && nargs >= 2 && (sym_flags(recv_sym) & SYMF_SIMD) != 0 {
            if msym == SYM_LOAD {
                let bw = sym_simd_w(recv_sym)
                if bw > 0 { try_prove_span(e, g_n_i0[ast_child(e, 0)], g_n_i0[ast_child(e, 1)], bw) }
            } else if msym == SYM_LOAD_VEC || msym == SYM_LOAD_I8 || msym == SYM_LOAD_U8 {
                let ln = sym_simd_ln(recv_sym)
                if ln > 0 { try_prove_span(e, g_n_i0[ast_child(e, 0)], g_n_i0[ast_child(e, 1)], ln) }
            } else if msym == SYM_LOAD_I16 || msym == SYM_LOAD_U16 {
                let ln = sym_simd_ln(recv_sym)
                if ln > 0 { try_prove_span(e, g_n_i0[ast_child(e, 0)], g_n_i0[ast_child(e, 1)], ln * 2) }
            }
        }
        if nargs >= 1 {
            if msym == CS_READ_U16_LE || msym == CS_READ_U16_BE || msym == CS_WRITE_U16_LE {
                try_prove_span(e, recv, g_n_i0[ast_child(e, 0)], 2)
            } else if msym == CS_READ_U32_LE || msym == CS_READ_U32_BE || msym == CS_READ_I32_LE ||
                msym == SYM_READ_F32_LE || msym == CS_WRITE_U32_LE || msym == CS_WRITE_F32_LE {
                try_prove_span(e, recv, g_n_i0[ast_child(e, 0)], 4)
            } else if msym == CS_READ_U64_LE || msym == CS_READ_U64_BE || msym == CS_READ_I64_LE ||
                msym == SYM_READ_F64_LE || msym == CS_WRITE_U64_LE || msym == CS_WRITE_F64_LE {
                try_prove_span(e, recv, g_n_i0[ast_child(e, 0)], 8)
            }
        }
        if nargs >= 2 && (msym == SYM_STORE || msym == SYM_STORE_VEC) && (sym_flags(r_tn) & SYMF_SIMD) != 0 {
            if msym == SYM_STORE {
                let bw = sym_simd_w(r_tn)
                if bw > 0 { try_prove_span(e, g_n_i0[ast_child(e, 0)], g_n_i0[ast_child(e, 1)], bw) }
            } else {
                let ln = sym_simd_ln(r_tn)
                if ln > 0 { try_prove_span(e, g_n_i0[ast_child(e, 0)], g_n_i0[ast_child(e, 1)], ln) }
            }
        }
        var is_user_mut_self = false
        var declared_read = false
        var is_ui_handle = false
        var ui_method: i64 = -1
        var impl_fn_node: i64 = -1
        if !is_mod_call && r_tn > 0 {
            is_ui_handle = (sym_flags(r_tn) & SYMF_UI_HANDLE) != 0
            let imf = chk_impl_method(r_tn, msym)
            impl_fn_node = imf
            if is_ui_handle {
                ui_method = imf
                if ui_method < 0 && g_chk_mod_std_ui >= 0 {
                    let pair = sym_concat_dot(r_tn, msym)
                    ui_method = g_impl_fn.get_or((g_chk_mod_std_ui << 32) | (pair & 0xFFFFFFFF), -1)
                }
            }
            if imf >= 0 && ast_clen(imf) > 0 {
                let p0 = ast_child(imf, 0)
                if g_n_kind[p0] == NK_PARAM && g_n_i2[p0] != 0 {
                    is_user_mut_self = g_n_i0[p0] == PM_MUT
                    declared_read = g_n_i0[p0] == PM_READ
                }
            }
        }
        let mfl = sym_flags(msym)
        let is_readonly_overload = declared_read || (msym == SYM_KEY && nargs == 0) ||
            (msym == SYM_TEXT && nargs == 0) || (msym == SYM_CLEAR && nargs == 1)
        if !is_mod_call && !is_ui_handle && !is_readonly_overload && recv_ty != TY_SIMD &&
            ((mfl & SYMF_MUTATING_MTH) != 0 || is_user_mut_self)
        {
            check_place_mutable(recv, g_n_start[recv], g_n_end[recv])
            check_active_borrows(recv, false, g_n_start[recv], g_n_end[recv])
            let rroot = root_place_sym(recv)
            if (mfl & SYMF_SHRINKING_MTH) != 0 || is_user_mut_self {
                dbm_invalidate_vec_len(rroot)
            } else {
                dbm_invalidate_vec_len_eq(rroot)
            }
        }
        var mfcl: i64 = if mod_fn_node >= 0 { ast_clen(mod_fn_node) } else { 0 }
        if mod_fn_node >= 0 {
            var expected_params: i64 = 0
            var pi: i64 = 0
            while pi < mfcl {
                if g_n_kind[ast_child(mod_fn_node, pi)] == NK_PARAM { expected_params += 1 }
                pi += 1
            }
            if nargs != expected_params {
                let lbl = if recv_is_path { str.concat(sym_str(recv_sym), str.concat(".", sym_str(msym))) } else { sym_str(msym) }
                diag_error(
                    "arity_mismatch",
                    str.concat("function `", str.concat(lbl, str.concat("` expects ", str.concat(str.from_i64(expected_params), str.concat(" argument(s), got ", str.from_i64(nargs)))))),
                    g_n_start[e], g_n_end[e], ""
                )
            }
        }
        var mp_cursor: i64 = 0
        var mp_idx: i64 = 0
        var i: i64 = 0
        while i < nargs {
            let arg = ast_child(e, i)
            let aval: i64 = g_n_i0[arg]
            var amode: i64 = g_n_i1[arg]
            var param_ty: i64 = TY_ANY
            if mod_fn_node >= 0 {
                while mp_cursor < mfcl {
                    let ch = ast_child(mod_fn_node, mp_cursor)
                    mp_cursor += 1
                    if g_n_kind[ch] == NK_PARAM {
                        if mp_idx == i {
                            if g_n_i0[ch] != PM_READ { amode = g_n_i0[ch] }
                            param_ty = chk_ty_from_type_node(g_n_i1[ch])
                            mp_idx += 1
                            break
                        }
                        mp_idx += 1
                    }
                }
            }
            let sh0 = g_chk_cl_hint_p0
            let sh1 = g_chk_cl_hint_p1
            let stn0 = g_chk_cl_hint_tn0
            if ui_method >= 0 && i + 1 < ast_clen(ui_method) && g_n_kind[aval] == NK_CLOSURE {
                let callback = g_n_i1[ast_child(ui_method, i + 1)]
                if callback >= 0 && g_n_kind[callback] == NK_TY_FN {
                    let p0 = if ast_clen(callback) > 0 { ast_child(callback, 0) } else { -1 }
                    let p1 = if ast_clen(callback) > 1 { ast_child(callback, 1) } else { -1 }
                    g_chk_cl_hint_p0 = chk_ty_from_type_node(p0)
                    g_chk_cl_hint_p1 = chk_ty_from_type_node(p1)
                    g_chk_cl_hint_tn0 = if g_chk_cl_hint_p0 == TY_NAMED { chk_tname_from_type_node(p0) } else { 0 }
                }
            }
            let aty = check_expr(aval, false)
            g_chk_cl_hint_p0 = sh0
            g_chk_cl_hint_p1 = sh1
            g_chk_cl_hint_tn0 = stn0
            if param_ty != TY_ANY && aty != TY_ANY && param_ty != aty {
                let lbl = if recv_is_path { str.concat(sym_str(recv_sym), str.concat(".", sym_str(msym))) } else { sym_str(msym) }
                diag_error(
                    "type_mismatch",
                    str.concat("argument type mismatch for `", str.concat(lbl, str.concat("`: expected `", str.concat(chk_ty_label(param_ty), str.concat("`, found `", str.concat(chk_ty_label(aty), "`")))))),
                    g_n_start[aval], g_n_end[aval], ""
                )
            }
            if !is_mod_call && msym == SYM_PUSH && i == 0 && recv_is_path && r_tn == SYM_VEC {
                let rli = loc_find_sym(recv_sym)
                if rli >= 0 && aty != TY_ANY {
                    let cur_ve: i64 = g_loc_velem[rli]
                    if cur_ve == TY_ANY {
                        g_loc_velem[rli] = aty
                        g_chk_fn_has_velem = 1
                        if aty == TY_FLOAT && g_loc_stmt_id[rli] >= 0 {
                            g_chk_f64_vecs.insert(g_loc_stmt_id[rli])
                        }
                    } else if cur_ve != aty && ((cur_ve == TY_FLOAT) != (aty == TY_FLOAT)) {
                        diag_error(
                            "type_mismatch",
                            str.concat("argument type mismatch for `Vec.push`: expected `", str.concat(chk_ty_label(cur_ve), str.concat("`, found `", str.concat(chk_ty_label(aty), "`")))),
                            g_n_start[aval], g_n_end[aval],
                            "use `Vec[f64].new()` for floats or keep element types consistent"
                        )
                    }
                }
            }
            if amode == PM_TAKE {
                check_active_borrows(aval, false, g_n_start[aval], g_n_end[aval])
                dbm_invalidate_var(root_place_sym(aval))
                mark_moved(aval, g_n_start[aval], g_n_end[aval])
            } else if amode == PM_MUT {
                check_place_mutable(aval, g_n_start[aval], g_n_end[aval])
                check_active_borrows(aval, false, g_n_start[aval], g_n_end[aval])
                if !(recv_ty == TY_SIMD && (msym == SYM_STORE || msym == SYM_STORE_VEC)) {
                    dbm_invalidate_var(root_place_sym(aval))
                }
            }
            i += 1
        }
        if mod_fn_node >= 0 {
            let fflags: i64 = g_n_i0[mod_fn_node]
            if discarded && (fflags & FN_MUST) != 0 {
                let lbl = if recv_is_path { str.concat(sym_str(recv_sym), str.concat(".", sym_str(msym))) } else { sym_str(msym) }
                diag_error("unused_must", str.concat("unused `must` return value from `", str.concat(lbl, "`")), g_n_start[e], g_n_end[e], "bind, return, or handle the returned value")
            }
            var ci: i64 = mp_cursor
            while ci < mfcl {
                let ch = ast_child(mod_fn_node, ci)
                let ck: i64 = g_n_kind[ch]
                if ck == NK_CLAUSE_EFF {
                    let lbl = if recv_is_path { str.concat(sym_str(recv_sym), str.concat(".", sym_str(msym))) } else { sym_str(msym) }
                    check_effect_requirement(g_n_sym0[ch], lbl, g_n_start[e], g_n_end[e])
                }
                ci += 1
            }
            if (g_n_i0[mod_fn_node] & FN_HAS_REQ) != 0 {
                let lbl = if recv_is_path { str.concat(sym_str(recv_sym), str.concat(".", sym_str(msym))) } else { sym_str(msym) }
                check_call_preconds(mod_fn_node, e, -1, lbl)
            }
        } else if impl_fn_node >= 0 && (g_n_i0[impl_fn_node] & FN_HAS_REQ) != 0 {
            check_call_preconds(impl_fn_node, e, recv, sym_str(msym))
        }
        g_chk_last_tn = chk_method_ret_tname(recv, msym, r_tn)
        return chk_method_ret_ty(recv, msym, recv_ty, r_tn, mod_fn_node)
    }

    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fsym: i64 = g_n_sym0[e]
        let _ = check_expr(base, false)
        let base_tn = g_chk_last_tn
        if base >= 0 && g_n_kind[base] == NK_PATH {
            let bsym: i64 = g_n_sym0[base]
            if loc_find_sym(bsym) < 0 {
                let tmod = mod_resolve_alias_sym(g_cur_mod, bsym)
                if tmod >= 0 {
                    let sym = mod_resolve_member_sym(tmod, fsym)
                    if sym < 0 {
                        diag_error(
                            "unknown_module_item",
                            str.concat("module `", str.concat(g_mod_key.get(tmod), str.concat("` has no item `", str.concat(sym_str(fsym), "`")))),
                            g_n_start[e], g_n_end[e], ""
                        )
                    } else if tmod != g_cur_mod && g_res_pub == 0 {
                        diag_error(
                            "private_item",
                            str.concat("item `", str.concat(sym_str(fsym), str.concat("` in module `", str.concat(g_mod_key.get(tmod), "` is private")))),
                            g_n_start[e], g_n_end[e], "mark it `pub` to access from another module"
                        )
                    } else if g_n_kind[sym] == NK_FN {
                        if (g_n_i0[sym] & FN_HAS_REQ) != 0 { g_req_unproved_fns.insert(sym) }
                    }
                    g_chk_last_tn = 0
                    return TY_ANY
                }
            }
        }
        if base_tn > 0 {
            let snode = chk_resolve_struct_node(base_tn)
            let fnode = chk_find_struct_field(snode, fsym)
            if fnode >= 0 {
                let fty: i64 = g_n_i0[fnode]
                g_chk_last_tn = chk_tname_from_type_node(fty)
                return chk_ty_from_type_node(fty)
            }
        }
        g_chk_last_tn = 0
        return TY_ANY
    }

    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        let inner: i64 = g_n_i1[e]
        let it = check_expr(inner, false)
        let itn = g_chk_last_tn
        if op == UOP_TAKE { mark_moved(inner, g_n_start[e], g_n_end[e]) }
        else if op == UOP_MUT { check_place_mutable(inner, g_n_start[e], g_n_end[e]) }
        else if op == UOP_NOT {
            if it != TY_ANY && it != TY_BOOL {
                diag_error("type_mismatch", str.concat("cannot apply `!` to `", str.concat(chk_ty_label(it), "`")), g_n_start[e], g_n_end[e], "")
            }
            g_chk_last_tn = 0
            return TY_BOOL
        } else if op == UOP_BITNOT {
            g_chk_last_tn = if it == TY_SIMD { itn } else { 0 }
            return if it == TY_SIMD { TY_SIMD } else { TY_INT }
        }
        g_chk_last_tn = if op == UOP_MUT || op == UOP_TAKE { itn } else { 0 }
        return it
    }

    if k == NK_IF {
        let cond: i64 = g_n_i0[e]
        let then_b: i64 = g_n_i1[e]
        let else_e: i64 = g_n_i2[e]
        let ct = check_expr(cond, false)
        if ct != TY_ANY && ct != TY_BOOL {
            diag_error("type_mismatch", str.concat("`if` condition must be `bool`, found `", str.concat(chk_ty_label(ct), "`")), g_n_start[cond], g_n_end[cond], "")
        }
        let nloc = g_loc_flags.len()
        let pre_mark = g_snap_fl.len()
        var i: i64 = 0
        while i < nloc {
            g_snap_fl.push(g_loc_flags[i])
            g_snap_lt.push(g_loc_lt_len[i])
            g_snap_hr.push(g_loc_headroom[i])
            g_snap_lo.push(g_loc_len_of[i])
            i += 1
        }
        apply_dbm_guard(cond)
        bind_condition_locals(cond)
        let then_ty = check_block(then_b)
        let then_tn = g_chk_last_tn
        loc_truncate(nloc)
        let then_mark = g_snap_fl.len()
        i = 0
        while i < nloc {
            g_snap_fl.push(g_loc_flags[i])
            g_snap_lt.push(g_loc_lt_len[i])
            g_snap_hr.push(g_loc_headroom[i])
            g_snap_lo.push(g_loc_len_of[i])
            let pi = pre_mark + i
            g_loc_flags[i] = g_snap_fl[pi]
            g_loc_lt_len[i] = g_snap_lt[pi]
            g_loc_headroom[i] = g_snap_hr[pi]
            g_loc_len_of[i] = g_snap_lo[pi]
            i += 1
        }
        if else_e < 0 && expr_always_exits(then_b) {
            g_snap_fl.set_len(pre_mark)
            g_snap_lt.set_len(pre_mark)
            g_snap_hr.set_len(pre_mark)
            g_snap_lo.set_len(pre_mark)
            apply_dbm_neg_guard(cond)
            g_chk_last_tn = then_tn
            return then_ty
        }
        if else_e >= 0 { let _ = check_expr(else_e, false) }
        i = 0
        while i < nloc {
            let efl: i64 = g_loc_flags[i]
            let tfl: i64 = g_snap_fl[then_mark + i]
            let pfl: i64 = g_snap_fl[pre_mark + i]
            let joined_dbm = (tfl & efl) & LF_DBM_MASK
            let base_fl = (pfl & ~LF_DBM_MASK) | ((tfl | efl) & LF_MOVED)
            g_loc_flags[i] = base_fl | joined_dbm
            let tlt: i64 = g_snap_lt[then_mark + i]
            if !dbm_id_eq(tlt, g_loc_lt_len[i]) {
                g_loc_lt_len[i] = 0
                g_loc_headroom[i] = 0
            } else {
                let thr: i64 = g_snap_hr[then_mark + i]
                if thr < g_loc_headroom[i] { g_loc_headroom[i] = thr }
            }
            if !dbm_id_eq(g_snap_lo[then_mark + i], g_loc_len_of[i]) { g_loc_len_of[i] = 0 }
            i += 1
        }
        g_snap_fl.set_len(pre_mark)
        g_snap_lt.set_len(pre_mark)
        g_snap_hr.set_len(pre_mark)
        g_snap_lo.set_len(pre_mark)
        g_chk_last_tn = then_tn
        return then_ty
    }

    if k == NK_RETURN {
        let rv: i64 = g_n_i0[e]
        if rv >= 0 {
            let rty = check_expr(rv, false)
            check_return_escape(rv, g_n_start[e], g_n_end[e])
            if g_cur_fn_ret_ty != TY_ANY && rty != TY_ANY && g_cur_fn_ret_ty != rty {
                diag_error("type_mismatch", str.concat("return type mismatch: expected `", str.concat(chk_ty_label(g_cur_fn_ret_ty), str.concat("`, found `", str.concat(chk_ty_label(rty), "`")))), g_n_start[e], g_n_end[e], "")
            }
        }
        g_chk_last_tn = 0
        return TY_ANY
    }

    if k == NK_BLOCK { return check_block(e) }

    if k == NK_WHILE {
        let cond: i64 = g_n_i0[e]
        let body: i64 = g_n_i1[e]
        let ct = check_expr(cond, false)
        if ct != TY_ANY && ct != TY_BOOL {
            diag_error("type_mismatch", str.concat("`while` condition must be `bool`, found `", str.concat(chk_ty_label(ct), "`")), g_n_start[cond], g_n_end[cond], "")
        }
        let nloc = g_loc_flags.len()
        if dbm_has_any_facts(nloc) { dbm_prescan_loop_mutations(body, nloc) }
        let smark = g_snap_fl.len()
        var i: i64 = 0
        while i < nloc {
            g_snap_fl.push(g_loc_flags[i])
            g_snap_lt.push(g_loc_lt_len[i])
            g_snap_hr.push(g_loc_headroom[i])
            g_snap_lo.push(g_loc_len_of[i])
            i += 1
        }
        g_loop_starts.push(g_n_start[e])
        apply_dbm_guard(cond)
        bind_condition_locals(cond)
        let _ = check_block(body)
        loc_truncate(nloc)
        let _ = g_loop_starts.pop()
        i = 0
        while i < nloc {
            let bfl: i64 = g_loc_flags[i]
            let sfl: i64 = g_snap_fl[smark + i]
            let joined_dbm = (bfl & sfl) & LF_DBM_MASK
            let base_fl = (sfl & ~LF_DBM_MASK) | (bfl & LF_MOVED)
            g_loc_flags[i] = base_fl | joined_dbm
            let slt: i64 = g_snap_lt[smark + i]
            if !dbm_id_eq(slt, g_loc_lt_len[i]) {
                g_loc_lt_len[i] = 0
                g_loc_headroom[i] = 0
            } else {
                let shr: i64 = g_snap_hr[smark + i]
                if shr < g_loc_headroom[i] { g_loc_headroom[i] = shr }
            }
            if !dbm_id_eq(g_snap_lo[smark + i], g_loc_len_of[i]) { g_loc_len_of[i] = 0 }
            i += 1
        }
        g_snap_fl.set_len(smark)
        g_snap_lt.set_len(smark)
        g_snap_hr.set_len(smark)
        g_snap_lo.set_len(smark)
        g_chk_last_tn = 0
        return TY_ANY
    }

    if k == NK_LOOP {
        let body: i64 = g_n_i0[e]
        let nloc = g_loc_flags.len()
        if dbm_has_any_facts(nloc) { dbm_prescan_loop_mutations(body, nloc) }
        g_loop_starts.push(g_n_start[e])
        let _ = check_block(body)
        let _ = g_loop_starts.pop()
        g_chk_last_tn = 0
        return TY_ANY
    }

    if k == NK_FOR {
        let iter_e: i64 = g_n_i0[e]
        let body: i64 = g_n_i1[e]
        let vsym: i64 = g_n_sym0[e]
        let _ = check_expr(iter_e, false)
        let mark = g_loc_flags.len()
        var fl: i64 = 0
        var lt_vec: i64 = 0
        if iter_e >= 0 && g_n_kind[iter_e] == NK_RANGE {
            let rlo: i64 = g_n_i0[iter_e]
            let rhi: i64 = g_n_i1[iter_e]
            let incl: i64 = g_n_i2[iter_e]
            if is_expr_nonneg(rlo) { fl = fl | LF_NONNEG }
            if incl == 0 && rhi >= 0 {
                lt_vec = expr_len_of_vec(rhi)
            }
        }
        loc_push(vsym, fl, 0, lt_vec, 0, 0)
        if dbm_has_any_facts(mark + 1) { dbm_prescan_loop_mutations(body, mark + 1) }
        g_loop_starts.push(g_n_start[e])
        let _ = check_block(body)
        let _ = g_loop_starts.pop()
        loc_truncate(mark)
        g_chk_last_tn = 0
        return TY_ANY
    }

    if k == NK_MATCH {
        let _ = check_expr(g_n_i0[e], false)
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n {
            let arm = ast_child(e, i)
            let mark = g_loc_flags.len()
            bind_pattern_locals(g_n_i0[arm])
            let gd: i64 = g_n_i1[arm]
            if gd >= 0 { let _ = check_expr(gd, false) }
            let _ = check_expr(g_n_i2[arm], false)
            loc_truncate(mark)
            i += 1
        }
        g_chk_last_tn = 0
        return TY_ANY
    }

    if k == NK_STRUCT_LIT {
        let ssym: i64 = g_n_sym0[e]
        let snode = chk_resolve_struct_node(ssym)
        let n = ast_clen(e)
        var seen_syms = Vec.with_capacity(n)
        var i: i64 = 0
        while i < n {
            let ch = ast_child(e, i)
            if g_n_kind[ch] == NK_ARG {
                let fsym: i64 = g_n_sym0[ch]
                let fval: i64 = g_n_i0[ch]
                let act_ty = check_expr(fval, false)
                let act_tn = g_chk_last_tn
                if snode >= 0 && ast_clen(snode) > 0 && fsym > 0 {
                    var dup = false
                    var si: i64 = 0
                    while si < seen_syms.len() {
                        if seen_syms[si] == fsym { dup = true; break }
                        si += 1
                    }
                    if dup {
                        diag_error(
                            "duplicate_field",
                            str.concat("duplicate field `", str.concat(sym_str(fsym), str.concat("` in struct literal `", str.concat(sym_str(ssym), "`")))),
                            g_n_start[ch], g_n_end[ch], ""
                        )
                    } else {
                        seen_syms.push(fsym)
                    }
                    let fnode = chk_find_struct_field(snode, fsym)
                    if fnode < 0 {
                        diag_error(
                            "unknown_field",
                            str.concat("struct `", str.concat(sym_str(ssym), str.concat("` has no field `", str.concat(sym_str(fsym), "`")))),
                            g_n_start[ch], g_n_end[ch], ""
                        )
                    } else {
                        let fty_node: i64 = g_n_i0[fnode]
                        let exp_ty = chk_ty_from_type_node(fty_node)
                        if exp_ty != TY_ANY && act_ty != TY_ANY && exp_ty != act_ty {
                            diag_error(
                                "type_mismatch",
                                str.concat("field `", str.concat(sym_str(fsym), str.concat("` of struct `", str.concat(sym_str(ssym), str.concat("`: expected `", str.concat(chk_ty_label(exp_ty), str.concat("`, found `", str.concat(chk_ty_label(act_ty), "`")))))))),
                                g_n_start[fval], g_n_end[fval], ""
                            )
                        } else if exp_ty == TY_NAMED && act_ty == TY_NAMED {
                            let exp_tn = chk_tname_from_type_node(fty_node)
                            if exp_tn > 0 && act_tn > 0 && exp_tn != act_tn {
                                if chk_resolve_struct_node(exp_tn) >= 0 && chk_resolve_struct_node(act_tn) >= 0 {
                                    diag_error(
                                        "type_mismatch",
                                        str.concat("field `", str.concat(sym_str(fsym), str.concat("` of struct `", str.concat(sym_str(ssym), str.concat("`: expected `", str.concat(sym_str(exp_tn), str.concat("`, found `", str.concat(sym_str(act_tn), "`")))))))),
                                        g_n_start[fval], g_n_end[fval], ""
                                    )
                                }
                            }
                        }
                    }
                }
            } else {
                let _ = check_expr(ch, false)
            }
            i += 1
        }
        if snode >= 0 && ast_clen(snode) > 0 {
            let nf = ast_clen(snode)
            var fi: i64 = 0
            while fi < nf {
                let f = ast_child(snode, fi)
                if g_n_kind[f] == NK_FIELD {
                    let req: i64 = g_n_sym0[f]
                    var found = false
                    var si: i64 = 0
                    while si < seen_syms.len() {
                        if seen_syms[si] == req { found = true; break }
                        si += 1
                    }
                    if !found {
                        diag_error(
                            "missing_field",
                            str.concat("missing field `", str.concat(sym_str(req), str.concat("` in initializer of struct `", str.concat(sym_str(ssym), "`")))),
                            g_n_start[e], g_n_end[e], ""
                        )
                    }
                }
                fi += 1
            }
        }
        g_chk_last_tn = ssym
        return TY_NAMED
    }

    if k == NK_VIEW {
        let is_html = g_n_i0[e] == VIEW_HTML
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n { check_view_node(ast_child(e, i), is_html); i += 1 }
        g_chk_last_tn = 0
        return if is_html { TY_STR } else { TY_NAMED }
    }

    if k == NK_ARRAY_LIT || k == NK_TUPLE {
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n { let _ = check_expr(ast_child(e, i), false); i += 1 }
        g_chk_last_tn = 0
        return TY_NAMED
    }

    if k == NK_CAST {
        let _ = check_expr(g_n_i0[e], false)
        let ty: i64 = g_n_i1[e]
        check_type_node(ty)
        g_chk_last_tn = 0
        return chk_ty_from_type_node(ty)
    }

    if k == NK_IS {
        let _ = check_expr(g_n_i0[e], false)
        g_chk_last_tn = 0
        return TY_BOOL
    }

    if k == NK_TRY || k == NK_THROW || k == NK_BECOME || k == NK_COMPTIME || k == NK_HANDLE {
        let _ = check_expr(g_n_i0[e], false)
        g_chk_last_tn = 0
        return TY_ANY
    }

    if k == NK_CATCH {
        let _ = check_expr(g_n_i0[e], false)
        let mark = g_loc_flags.len()
        let bsym: i64 = g_n_sym0[e]
        if bsym > 0 { loc_push(bsym, 0, 0, 0, 0, 0) }
        let _ = check_expr(g_n_i1[e], false)
        loc_truncate(mark)
        g_chk_last_tn = 0
        return TY_ANY
    }

    if k == NK_RANGE {
        let _ = check_expr(g_n_i0[e], false)
        let _ = check_expr(g_n_i1[e], false)
        g_chk_last_tn = 0
        return TY_ANY
    }

    if k == NK_CLOSURE {
        let mark = g_loc_flags.len()
        let saved_ret_ty = g_cur_fn_ret_ty
        let hp0 = g_chk_cl_hint_p0
        let hp1 = g_chk_cl_hint_p1
        let htn0 = g_chk_cl_hint_tn0
        g_chk_cl_hint_p0 = TY_ANY
        g_chk_cl_hint_p1 = TY_ANY
        g_chk_cl_hint_tn0 = 0
        g_cur_fn_ret_ty = TY_ANY
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n {
            let p = ast_child(e, i)
            var fl: i64 = LF_PARAM
            if g_n_i0[p] == PM_MUT { fl = fl | LF_MUT }
            let pty: i64 = g_n_i1[p]
            if pty >= 0 { check_type_node(pty) }
            var cty = chk_ty_from_type_node(pty)
            var ctn = chk_tname_from_type_node(pty)
            if cty == TY_ANY {
                if i == 0 && hp0 != TY_ANY { cty = hp0 }
                else if i == 1 && hp1 != TY_ANY { cty = hp1 }
            }
            if ctn == 0 && i == 0 && htn0 > 0 { ctn = htn0 }
            loc_push_ty(g_n_sym0[p], fl, 0, 0, 0, 0, cty, ctn)
            i += 1
        }
        let _ = check_expr(g_n_i0[e], false)
        g_cur_fn_ret_ty = saved_ret_ty
        loc_truncate(mark)
        g_chk_last_tn = 0
        return TY_FN
    }

    if k == NK_WITH {
        let nh = ast_clen(e)
        let mark = g_active_with_effs.len()
        var i: i64 = 0
        while i < nh {
            let h = ast_child(e, i)
            let _ = check_expr(h, false)
            if g_n_kind[h] == NK_METHOD_CALL {
                let r: i64 = g_n_i0[h]
                if r >= 0 && g_n_kind[r] == NK_PATH {
                    let rsym: i64 = g_n_sym0[r]
                    if rsym == SYM_FS {
                        g_active_with_effs.push(CS_FS_READ)
                        g_active_with_effs.push(CS_FS_WRITE)
                    } else {
                        g_active_with_effs.push(rsym)
                    }
                }
            } else if g_n_kind[h] == NK_PATH || g_n_kind[h] == NK_CALL {
                g_active_with_effs.push(SYM_ALL)
            }
            i += 1
        }
        let _ = check_block(g_n_i0[e])
        g_active_with_effs.set_len(mark)
        g_chk_last_tn = 0
        return TY_ANY
    }

    if k == NK_INTERP_STR {
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n { let _ = check_expr(ast_child(e, i), false); i += 1 }
        g_chk_last_tn = 0
        return TY_STR
    }

    if k == NK_LIT_TAGSTR {
        let tsym: i64 = g_n_sym1[e]
        let body = ast_str0(e)
        if tsym == SYM_RE { check_regex_literal(body, g_n_start[e], g_n_end[e]) }
        else if tsym == SYM_SQL { check_sql_literal(body, g_n_i0[e], g_n_start[e], g_n_end[e]) }
        g_chk_last_tn = 0
        return TY_STR
    }

    TY_ANY
}

fn bind_condition_locals(cond: i64) {
    if cond < 0 { return }
    let k: i64 = g_n_kind[cond]
    if k == NK_IS { bind_pattern_locals(g_n_i1[cond]); return }
    if k == NK_BINARY && g_n_i0[cond] == BOP_AND {
        bind_condition_locals(g_n_i1[cond])
        bind_condition_locals(g_n_i2[cond])
    }
}

fn bind_pattern_locals(pat: i64) {
    if pat < 0 { return }
    let k: i64 = g_n_kind[pat]
    if k == NK_PAT_IDENT {
        let nsym: i64 = g_n_sym0[pat]
        if nsym != SYM_UNDERSCORE && nsym > 0 {
            let fl = if g_n_i0[pat] != 0 { LF_MUT } else { 0 }
            loc_push(nsym, fl, 0, 0, 0, 0)
        }
        return
    }
    let n = ast_clen(pat)
    var i: i64 = 0
    while i < n { bind_pattern_locals(ast_child(pat, i)); i += 1 }
}

fn check_return_escape(rv: i64, st: i64, en: i64) {
    if g_cur_fn_ret_is_ref == 0 { return }
    if rv >= 0 && g_n_kind[rv] == NK_PATH {
        let nsym: i64 = g_n_sym0[rv]
        let idx = loc_find_sym(nsym)
        if idx >= 0 {
            let prov: i64 = g_loc_prov[idx]
            if prov > 0 {
                diag_error(
                    "dangling_ref_escape",
                    str.concat("cannot return reference `", str.concat(sym_str(nsym), str.concat("` borrowing local `", str.concat(sym_str(prov), "`")))),
                    st, en,
                    "return an owned value or borrow from a function parameter"
                )
            } else if (g_loc_flags[idx] & LF_PARAM) == 0 && (g_loc_flags[idx] & LF_REF) == 0 {
                diag_error(
                    "dangling_ref_escape",
                    str.concat("cannot return reference to local variable `", str.concat(sym_str(nsym), "`")),
                    st, en,
                    "return an owned value instead"
                )
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Function & Module Driver
// ---------------------------------------------------------------------------
fn check_fn_node(f: i64, owner_sym: i64) {
    let body: i64 = g_n_i2[f]
    if body < 0 { return }
    g_chk_fn_count += 1
    g_cur_mod = g_n_mod[f]
    g_cur_fn_body = body
    g_chk_fn_has_velem = 0
    g_loop_starts.clear()

    g_cur_fn_is_main_or_test = if g_cur_mod == 0 && g_n_sym0[f] == SYM_MAIN { 1 } else { 0 }

    let ret_ty: i64 = g_n_i1[f]
    if ret_ty >= 0 { check_type_node(ret_ty) }
    g_cur_fn_ret_is_ref = if ret_ty >= 0 && g_n_kind[ret_ty] == NK_TY_REF { 1 } else { 0 }
    g_cur_fn_ret_ty = chk_ty_from_type_node(ret_ty)

    g_cur_fn_effs.clear()
    g_active_with_effs.clear()
    let mark = g_loc_flags.len()

    let n = ast_clen(f)
    var i: i64 = 0
    while i < n {
        let ch = ast_child(f, i)
        let ck: i64 = g_n_kind[ch]
        if ck == NK_PARAM {
            let psym: i64 = g_n_sym0[ch]
            var fl: i64 = LF_PARAM
            if g_n_i0[ch] == PM_MUT || g_n_i0[ch] == PM_TAKE { fl = fl | LF_MUT }
            let pty: i64 = g_n_i1[ch]
            if pty >= 0 { check_type_node(pty) }
            if pty >= 0 && g_n_kind[pty] == NK_TY_REFINED {
                g_proved_refines += 1
                apply_dbm_guard(g_n_i1[pty])
            }
            var pt = chk_ty_from_type_node(pty)
            var ptn = chk_tname_from_type_node(pty)
            if g_n_i2[ch] != 0 && owner_sym > 0 {
                pt = TY_NAMED
                ptn = owner_sym
            }
            loc_push_ty(psym, fl, 0, 0, 0, 0, pt, ptn)
            if ptn == SYM_VEC {
                let pve = chk_vec_elem_ty_from_type(pty)
                if pve != TY_ANY {
                    g_loc_velem[g_loc_flags.len() - 1] = pve
                    g_chk_fn_has_velem = 1
                }
            }
        } else if ck == NK_CLAUSE_EFF {
            g_cur_fn_effs.push(g_n_sym0[ch])
        } else if ck == NK_CLAUSE_REQ {
            let req_e: i64 = g_n_i0[ch]
            let rty = check_expr(req_e, false)
            if rty != TY_ANY && rty != TY_BOOL {
                diag_error(
                    "type_mismatch",
                    str.concat("`requires` condition must be `bool`, found `", str.concat(chk_ty_label(rty), "`")),
                    g_n_start[req_e], g_n_end[req_e], ""
                )
            }
            apply_dbm_guard(req_e)
        }
        i += 1
    }

    if (g_n_i0[f] & FN_EXPR_BODY) != 0 {
        let bt = check_expr(body, ret_ty < 0)
        check_return_escape(body, g_n_start[body], g_n_end[body])
        if g_cur_fn_ret_ty != TY_ANY && bt != TY_ANY && g_cur_fn_ret_ty != bt {
            diag_error("type_mismatch", str.concat("return type mismatch: expected `", str.concat(chk_ty_label(g_cur_fn_ret_ty), str.concat("`, found `", str.concat(chk_ty_label(bt), "`")))), g_n_start[body], g_n_end[body], "")
        }
    } else {
        let tt = check_block_with_void(body, ret_ty < 0)
        let tail: i64 = g_n_i0[body]
        if tail >= 0 {
            check_return_escape(tail, g_n_start[tail], g_n_end[tail])
            if g_cur_fn_ret_ty != TY_ANY && tt != TY_ANY && g_cur_fn_ret_ty != tt {
                diag_error("type_mismatch", str.concat("return type mismatch: expected `", str.concat(chk_ty_label(g_cur_fn_ret_ty), str.concat("`, found `", str.concat(chk_ty_label(tt), "`")))), g_n_start[tail], g_n_end[tail], "")
            }
        }
    }
    loc_truncate(mark)
    g_cur_fn_body = -1
    g_loop_starts.clear()
}

pub fn check_module(mod_node: i64) -> i64 {
    chk_init()
    let n = ast_clen(mod_node)
    // Pass 1: register top-level effects, globals, and impl methods per module
    var i: i64 = 0
    while i < n {
        let it = ast_child(mod_node, i)
        let k: i64 = g_n_kind[it]
        let mid: i64 = g_n_mod[it]
        if k == NK_EFFECT {
            g_eff_map.insert(g_n_sym0[it], 1)
        } else if k == NK_CONST {
            let mk = (mid << 32) | (g_n_sym0[it] & 0xFFFFFFFF)
            g_global_mut.insert(mk, 1)
            var cty = chk_ty_from_type_node(g_n_i0[it])
            if cty == TY_ANY { cty = chk_infer_expr_ty(g_n_i1[it]) }
            g_global_ty.insert(mk, cty)
        } else if k == NK_STATIC {
            let mk = (mid << 32) | (g_n_sym0[it] & 0xFFFFFFFF)
            g_global_mut.insert(mk, if g_n_i2[it] != 0 { 2 } else { 1 })
            var sty = chk_ty_from_type_node(g_n_i0[it])
            if sty == TY_ANY { sty = chk_infer_expr_ty(g_n_i1[it]) }
            g_global_ty.insert(mk, sty)
        } else if k == NK_IMPL {
            let target_sym: i64 = g_n_sym0[it]
            let mn = ast_clen(it)
            var j: i64 = 0
            while j < mn {
                let mf = ast_child(it, j)
                let pair = sym_concat_dot(target_sym, g_n_sym0[mf])
                g_impl_fn.insert((mid << 32) | (pair & 0xFFFFFFFF), mf)
                j += 1
            }
        }
        i += 1
    }

    // Pass 2: check all function, impl method, struct/global type annotations, and test bodies
    i = 0
    while i < n {
        let it = ast_child(mod_node, i)
        let k: i64 = g_n_kind[it]
        let mid: i64 = g_n_mod[it]
        if k == NK_FN {
            check_fn_node(it, 0)
        } else if k == NK_IMPL {
            let target_sym: i64 = g_n_sym0[it]
            let mn = ast_clen(it)
            var j: i64 = 0
            while j < mn {
                check_fn_node(ast_child(it, j), target_sym)
                j += 1
            }
        } else if k == NK_STRUCT && g_mod_from_gmeta[mid] == 0 {
            g_cur_mod = mid
            var fi: i64 = 0
            while fi < ast_clen(it) {
                check_type_node(g_n_i0[ast_child(it, fi)])
                fi += 1
            }
        } else if (k == NK_CONST || k == NK_STATIC) && g_mod_from_gmeta[mid] == 0 {
            g_cur_mod = mid
            g_cur_fn_is_main_or_test = 0
            g_cur_fn_effs.clear()
            g_active_with_effs.clear()
            check_type_node(g_n_i0[it])
            if g_n_i1[it] >= 0 { let _ = check_expr(g_n_i1[it], false) }
        } else if k == NK_TEST {
            g_chk_fn_count += 1
            g_cur_mod = g_n_mod[it]
            g_cur_fn_body = g_n_i0[it]
            g_chk_fn_has_velem = 0
            g_loop_starts.clear()
            g_cur_fn_is_main_or_test = 1
            g_cur_fn_ret_is_ref = 0
            g_cur_fn_ret_ty = TY_ANY
            g_cur_fn_effs.clear()
            g_active_with_effs.clear()
            let _ = check_block(g_n_i0[it])
            g_cur_fn_body = -1
            g_loop_starts.clear()
        }
        i += 1
    }
    diag_error_count()
}

pub fn chk_checked_fn_count() -> i64 { g_chk_fn_count }
