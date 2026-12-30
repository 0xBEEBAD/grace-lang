// compiler/checker.grace — High-Speed Symbol-Driven Semantic Checker,
// Borrow/Provenance/Effect/Must Verifier, Compile-Time Regex/SQL/HTML Validator,
// and Zero-Allocation Octagon/DBM Bounds & Div0 Prover.

use std.str
use std.bits
use std.collections.{HashMap, HashSet}
use compiler.ast.*
use compiler.view_dsl.*

// ---------------------------------------------------------------------------
// Global Checker Symbol Tables (Integer-Keyed, Zero String Allocations!)
// ---------------------------------------------------------------------------
static mut g_chk_inited: i64 = 0

static mut g_eff_map: HashMap    = 0 // eff_sym -> 1
static mut g_global_mut: HashMap = 0 // (mid << 32) | sym -> 1 (const/static) | 2 (static mut)
static mut g_global_ty: HashMap  = 0 // (mid << 32) | sym -> TY_*
static mut g_global_tn: HashMap  = 0 // (mid << 32) | sym -> tname SymId
static mut g_global_tnode: HashMap = 0 // (mid << 32) | sym -> canonical tnode
static mut g_global_tup: HashMap = 0 // (mid << 32) | sym -> tuple signature SymId
static mut g_global_ity: HashMap = 0 // (mid << 32) | sym -> ITY_*
static mut g_impl_fn: HashMap    = 0 // (mid << 32) | sym_concat_dot(target, method) -> fn_node
static mut g_var_seen: HashMap   = 0 // (mid << 32) | vsym -> first enum node
static mut g_var_ambig: HashMap  = 0 // (mid << 32) | vsym -> 1 if ambiguous across enums in mid
static mut g_chk_has_alias: i64  = 0 // 1 if any NK_TYPE_ALIAS exists in the program
static mut g_struct_has_drop: HashSet  = 0 // NK_STRUCT node_id -> has fn __drop
static mut g_struct_is_copy: HashSet   = 0 // NK_STRUCT node_id -> valid `copy struct`
static mut g_enum_has_payload: HashSet = 0 // NK_ENUM node_id -> has >= 1 payload variant

// Static checker type tags
const TY_ANY: i64   = 0
const TY_INT: i64   = 1
const TY_FLOAT: i64 = 2
const TY_BOOL: i64  = 3
const TY_STR: i64   = 4
const TY_FN: i64    = 5
const TY_NAMED: i64 = 6
const TY_SIMD: i64  = 7

// Canonical nominal type IDs:
//   0         = unknown / generic / trait / unconstrained
//   >= 1      = AST node (tnode - 1) of NK_STRUCT or NK_ENUM
//   -1        = tuple type (structural signature in g_loc_tup / g_chk_last_tup)
//   <= -101   = ambient builtin concrete type (sym = -(tnode + 100))
const TNODE_NONE: i64  = 0
const TNODE_TUPLE: i64 = -1

// Narrow & unsigned integer subtype tags
const ITY_NONE: i64 = 0
const ITY_I8: i64   = 1
const ITY_U8: i64   = 2
const ITY_I16: i64  = 3
const ITY_U16: i64  = 4
const ITY_I32: i64  = 5
const ITY_U32: i64  = 6
const ITY_U64: i64  = 7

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
static mut g_loc_tnode: Vec     = 0 // canonical nominal ID (0 if none)
static mut g_loc_tup: Vec       = 0 // tuple signature SymId (0 if non-tuple)
static mut g_loc_ity: Vec       = 0 // narrow/unsigned integer subtype (ITY_*)
static mut g_loc_refine: Vec    = 0 // NK_TY_REFINED AST node (-1 if none)
static mut g_loc_velem: Vec     = 0 // Vec element TY_* (TY_ANY if unresolved / non-Vec)
static mut g_loc_stmt_id: Vec   = 0 // NK_STMT_LET/VAR node for bare Vec.new() (-1 otherwise)
static mut g_loc_blk_depth: Vec = 0 // lexical block depth at local declaration
static mut g_loc_arena_src: Vec = 0 // active arena depth (>0) if local holds arena-allocated value
static mut g_chk_fn_has_velem: i64 = 0

// Overflow string pool for multi-vec DBM lists ("a|b") & multi-proj borrows ("p.x,q.y")
static mut g_chk_str_pool: StrVec = 0

// Reusable DBM snapshot stack for `if` / `while` / `&&` (zero heap alloc per branch!)
static mut g_snap_fl: Vec = 0
static mut g_snap_lt: Vec = 0
static mut g_snap_hr: Vec = 0
static mut g_snap_lo: Vec = 0
static mut g_snap_cv: Vec = 0
static mut g_call_mproj_stk: Vec = 0
static mut g_call_arg_provs: Vec = 0
static mut g_call_arg_arenas: Vec = 0
static mut g_arena_loc_marks: Vec = 0

const LF_MUT: i64        = 1
const LF_MOVED: i64      = 2
const LF_REF: i64        = 4
const LF_PARAM: i64      = 8
const LF_NONNEG: i64     = 16
const LF_NONZERO: i64    = 32
const LF_POS: i64        = 64
const LF_HAS_CONST: i64  = 128
const LF_TAKE_PARAM: i64 = 256
const LF_BORROWED: i64   = 512
const LF_OWNED_VAL: i64  = 1024
const LF_SAFE_IDX: i64   = 2048 // i64 strictly in [0, SAFE_IDX_MAX] (overflow-free for `+ small_step`)
const LF_DBM_MASK: i64   = 2288 // LF_NONNEG | LF_NONZERO | LF_POS | LF_HAS_CONST | LF_SAFE_IDX

const SAFE_IDX_MAX: i64  = 0x00FFFFFFFFFFFFFF // 2^56 - 1
const SAFE_STEP_MAX: i64 = 1048576            // 2^20

// Encoded provenance origins (1..999999 = local/param slot index + 1; immune to shadowing!)
const PROV_SLOT_MAX: i64    = 999999
const PROV_TEMP: i64        = 1000001
const PROV_STATIC_OWN: i64  = 1000002
const PROV_ESCAPED_LOC: i64 = 1000003
const PROV_STATIC_REF: i64  = 1000004

// 3-valued static precondition verdict
const REQ_VIOLATED: i64 = -1
const REQ_UNKNOWN: i64  = 0
const REQ_PROVED: i64   = 1
static mut g_chk_ce_ok: i64      = 0
static mut g_chk_ce_ity: i64     = 0
static mut g_chk_ce_untyped: i64 = 0
static mut g_chk_param_ity: i64  = 0
static mut g_chk_init_cval: i64  = 0

// Current function context
static mut g_cur_mod: i64 = 0
static mut g_cur_fn_node: i64 = -1
static mut g_cur_fn_has_ens: i64 = 0
static mut g_cur_fn_body: i64 = -1
static mut g_cur_fn_is_main_or_test: i64 = 0
static mut g_cur_fn_ret_is_ref: i64 = 0
static mut g_cur_fn_ret_is_mut_ref: i64 = 0
static mut g_cur_fn_ret_prov: i64 = 0
static mut g_cur_fn_ret_allows_static: i64 = 0
static mut g_cur_fn_ret_has_prov: i64 = 0
static mut g_cur_fn_is_drop: i64 = 0
static mut g_cur_fn_is_generic_tmpl: i64 = 0
static mut g_cur_fn_ret_ty: i64 = 0
static mut g_cur_fn_ret_ty_node: i64 = -1
static mut g_cur_fn_ret_tnode: i64 = 0
static mut g_cur_fn_ret_tup: i64 = 0
static mut g_cur_fn_ret_ity: i64 = 0
static mut g_cur_fn_ret_refine: i64 = -1
static mut g_cur_owner_sym: i64 = 0
static mut g_cur_owner_tnode: i64 = 0
static mut g_cur_blk_depth: i64 = 0
static mut g_cur_arena_depth: i64 = 0
static mut g_cur_fn_effs: Vec = 0      // SymIds
static mut g_active_with_effs: Vec = 0 // SymIds
static mut g_loop_starts: Vec = 0
static mut g_active_ref_count: i64 = 0
static mut g_chk_fn_count: i64 = 0
static mut g_chk_cl_hint_p0: i64 = 0
static mut g_chk_cl_hint_p1: i64 = 0
static mut g_chk_cl_hint_tn0: i64 = 0 // SymId
static mut g_chk_last_tn: i64 = 0     // auxiliary return channel for check_expr() -> tname SymId
static mut g_chk_last_tnode: i64 = 0  // auxiliary return channel -> canonical tnode
static mut g_chk_last_tup: i64 = 0    // auxiliary return channel -> tuple signature SymId
static mut g_chk_last_ity: i64 = 0    // auxiliary return channel -> ITY_*
static mut g_chk_last_field_ty: i64 = -1 // auxiliary return channel -> NK_FIELD type node
static mut g_chk_last_prov: i64 = 0   // auxiliary return channel -> provenance origin set
static mut g_chk_last_arena: i64 = 0  // auxiliary return channel -> active arena depth (>0)
static mut g_chk_last_is_ref_val: i64 = 0 // 1 if expr returns a ref / borrowed handle
static mut g_chk_last_is_mut: i64 = 0 // 1 if expr is a mutable place / ref mut
static mut g_chk_last_escaped_name: str = ""
static mut g_chk_checking_tail: i64 = 0
static mut g_chk_in_ret_pos: i64 = 0
static mut g_chk_bind_sym: i64 = 0
static mut g_chk_bind_expr: i64 = -1
static mut g_chk_bind_ity: i64 = 0
static mut g_dbm_subst_from: i64 = 0
static mut g_dbm_subst_to: i64 = 0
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
static mut CS_RESULT: i64 = 0
static mut CS_SELF_UPPER: i64 = 0
static mut CS_NAMED_STUB: i64 = 0
static mut CS_I8: i64 = 0
static mut CS_U8: i64 = 0
static mut CS_I16: i64 = 0
static mut CS_U16: i64 = 0
static mut CS_I32: i64 = 0
static mut CS_U32: i64 = 0
static mut CS_U64: i64 = 0
static mut CS_USIZE: i64 = 0
static mut CS_FROM_STR: i64 = 0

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
    CS_RESULT = sym_intern_str("result")
    CS_SELF_UPPER = sym_intern_str("Self")
    CS_NAMED_STUB = sym_intern_str("__named")
    CS_I8 = sym_intern_str("i8")
    CS_U8 = sym_intern_str("u8")
    CS_I16 = sym_intern_str("i16")
    CS_U16 = sym_intern_str("u16")
    CS_I32 = sym_intern_str("i32")
    CS_U32 = sym_intern_str("u32")
    CS_U64 = sym_intern_str("u64")
    CS_USIZE = sym_intern_str("usize")
    CS_FROM_STR = sym_intern_str("from_str")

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
    g_ens_unproved_fns.clear()
    g_refine_unproved.clear()
    g_refine_checked.clear()
    g_chk_f64_vecs.clear()
    g_chk_ran = 1
    g_chk_fn_has_velem = 0
    g_chk_has_alias = 0
    g_chk_mod_std_str = g_mod_by_key.get_or("std.str", -2)
    g_chk_mod_std_ui = g_mod_by_key.get_or("std.ui", -1)
    if g_chk_inited == 1 {
        g_eff_map.clear()
        g_global_mut.clear()
        g_global_ty.clear()
        g_global_tn.clear()
        g_global_tnode.clear()
        g_global_tup.clear()
        g_global_ity.clear()
        g_impl_fn.clear()
        g_var_seen.clear()
        g_var_ambig.clear()
        g_struct_has_drop.clear()
        g_struct_is_copy.clear()
        g_enum_has_payload.clear()
        loc_truncate(0)
        g_chk_str_pool.clear()
        g_snap_fl.clear()
        g_snap_lt.clear()
        g_snap_hr.clear()
        g_snap_lo.clear()
        g_snap_cv.clear()
        g_call_mproj_stk.clear()
        g_call_arg_provs.clear()
        g_call_arg_arenas.clear()
        g_arena_loc_marks.clear()
        g_cur_fn_effs.clear()
        g_active_with_effs.clear()
        g_loop_starts.clear()
        g_active_ref_count = 0
        g_chk_fn_count = 0
        g_chk_cl_hint_p0 = TY_ANY
        g_chk_cl_hint_p1 = TY_ANY
        g_chk_cl_hint_tn0 = 0
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        g_chk_last_prov = 0
        g_chk_last_arena = 0
        g_chk_last_is_ref_val = 0
        g_chk_last_is_mut = 0
        g_chk_last_escaped_name = ""
        g_cur_mod = 0
        g_cur_fn_node = -1
        g_cur_fn_has_ens = 0
        g_cur_fn_body = -1
        g_cur_fn_ret_is_ref = 0
        g_cur_fn_ret_is_mut_ref = 0
        g_cur_fn_ret_prov = 0
        g_cur_fn_ret_allows_static = 0
        g_cur_fn_ret_has_prov = 0
        g_cur_fn_is_drop = 0
        g_cur_fn_is_generic_tmpl = 0
        g_cur_fn_ret_ty = TY_ANY
        g_cur_fn_ret_ty_node = -1
        g_cur_fn_ret_tnode = 0
        g_cur_fn_ret_tup = 0
        g_cur_fn_ret_ity = 0
        g_cur_fn_ret_refine = -1
        g_cur_owner_sym = 0
        g_cur_owner_tnode = 0
        g_cur_blk_depth = 0
        g_cur_arena_depth = 0
        g_chk_checking_tail = 0
        g_chk_in_ret_pos = 0
        g_chk_bind_sym = 0
        g_chk_bind_expr = -1
        g_chk_bind_ity = 0
        g_chk_ce_ok = 0
        g_chk_ce_ity = 0
        g_chk_ce_untyped = 0
        g_chk_param_ity = 0
        g_chk_init_cval = 0
        g_dbm_subst_from = 0
        g_dbm_subst_to = 0
        chk_ensure_sym_table()
        return
    }
    g_eff_map      = HashMap.with_capacity(32)
    g_global_mut   = HashMap.with_capacity(256)
    g_global_ty    = HashMap.with_capacity(256)
    g_global_tn    = HashMap.with_capacity(256)
    g_global_tnode = HashMap.with_capacity(256)
    g_global_tup   = HashMap.with_capacity(64)
    g_global_ity   = HashMap.with_capacity(64)
    g_impl_fn      = HashMap.with_capacity(256)
    g_var_seen     = HashMap.with_capacity(64)
    g_var_ambig    = HashMap.with_capacity(16)
    g_struct_has_drop  = HashSet.with_capacity(32)
    g_struct_is_copy   = HashSet.with_capacity(16)
    g_enum_has_payload = HashSet.with_capacity(32)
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
    g_loc_tnode  = Vec.with_capacity(128)
    g_loc_tup    = Vec.with_capacity(128)
    g_loc_ity    = Vec.with_capacity(128)
    g_loc_refine = Vec.with_capacity(128)
    g_loc_velem  = Vec.with_capacity(128)
    g_loc_stmt_id = Vec.with_capacity(128)
    g_loc_blk_depth = Vec.with_capacity(128)
    g_loc_arena_src = Vec.with_capacity(128)
    g_chk_str_pool = StrVec.with_capacity(64)
    g_snap_fl    = Vec.with_capacity(512)
    g_snap_lt    = Vec.with_capacity(512)
    g_snap_hr    = Vec.with_capacity(512)
    g_snap_lo    = Vec.with_capacity(512)
    g_snap_cv    = Vec.with_capacity(512)
    g_call_mproj_stk = Vec.with_capacity(32)
    g_call_arg_provs = Vec.with_capacity(64)
    g_call_arg_arenas = Vec.with_capacity(64)
    g_arena_loc_marks = Vec.with_capacity(8)
    g_cur_fn_effs = Vec.with_capacity(16)
    g_active_with_effs = Vec.with_capacity(16)
    g_loop_starts = Vec.with_capacity(16)
    g_active_ref_count = 0
    g_chk_fn_count = 0
    g_chk_cl_hint_p0 = TY_ANY
    g_chk_cl_hint_p1 = TY_ANY
    g_chk_cl_hint_tn0 = 0
    g_chk_last_tn = 0
    g_chk_last_tnode = 0
    g_chk_last_tup = 0
    g_chk_last_ity = 0
    g_chk_last_prov = 0
    g_chk_last_arena = 0
    g_chk_last_is_ref_val = 0
    g_chk_last_is_mut = 0
    g_chk_last_escaped_name = ""
    g_cur_mod = 0
    g_cur_fn_node = -1
    g_cur_fn_has_ens = 0
    g_cur_fn_body = -1
    g_cur_fn_ret_is_ref = 0
    g_cur_fn_ret_is_mut_ref = 0
    g_cur_fn_ret_prov = 0
    g_cur_fn_ret_allows_static = 0
    g_cur_fn_ret_has_prov = 0
    g_cur_fn_is_drop = 0
    g_cur_fn_is_generic_tmpl = 0
    g_cur_fn_ret_ty = TY_ANY
    g_cur_fn_ret_ty_node = -1
    g_cur_fn_ret_tnode = 0
    g_cur_fn_ret_tup = 0
    g_cur_fn_ret_ity = 0
    g_cur_fn_ret_refine = -1
    g_cur_owner_sym = 0
    g_cur_owner_tnode = 0
    g_cur_blk_depth = 0
    g_cur_arena_depth = 0
    g_chk_checking_tail = 0
    g_chk_bind_sym = 0
    g_chk_bind_expr = -1
    g_chk_bind_ity = 0
    g_chk_ce_ok = 0
    g_chk_ce_ity = 0
    g_chk_ce_untyped = 0
    g_chk_param_ity = 0
    g_chk_init_cval = 0
    g_dbm_subst_from = 0
    g_dbm_subst_to = 0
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
    g_loc_tnode.push(0)
    g_loc_tup.push(0)
    g_loc_ity.push(ITY_NONE)
    g_loc_refine.push(-1)
    g_loc_velem.push(TY_ANY)
    g_loc_stmt_id.push(-1)
    g_loc_blk_depth.push(g_cur_blk_depth)
    g_loc_arena_src.push(0)
}

fn loc_push_full(sym: i64, flags: i64, prov: i64, lt_len: i64, len_of: i64, cval: i64, ty: i64, tname: i64, tnode: i64, tup: i64, ity: i64, refine: i64) {
    loc_push_ty(sym, flags, prov, lt_len, len_of, cval, ty, tname)
    let slot = g_loc_flags.len() - 1
    g_loc_tnode[slot] = tnode
    g_loc_tup[slot] = tup
    g_loc_ity[slot] = ity
    g_loc_refine[slot] = refine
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
    g_loc_tnode.set_len(mark)
    g_loc_tup.set_len(mark)
    g_loc_ity.set_len(mark)
    g_loc_refine.set_len(mark)
    g_loc_velem.set_len(mark)
    g_loc_stmt_id.set_len(mark)
    g_loc_blk_depth.set_len(mark)
    g_loc_arena_src.set_len(mark)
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

@inline
fn chk_is_ambient_builtin_sym(sym: i64) -> bool {
    sym == SYM_VEC || sym == SYM_BYTES || sym == SYM_STRVEC || sym == SYM_SB || sym == SYM_ARENA
}

fn chk_resolve_type_path_def(ty: i64) -> i64 {
    let full_sym: i64 = g_n_sym0[ty]
    let last_sym: i64 = g_n_sym1[ty]
    let tmod: i64 = g_n_mod[ty]
    if full_sym != last_sym {
        let dot = sym_find_dot(full_sym)
        if dot > 0 {
            let target = mod_resolve_alias_sym(tmod, sym_prefix_sym(full_sym, dot))
            if target >= 0 { return mod_resolve_member_sym(target, last_sym) }
        }
        return -1
    }
    mod_resolve_local_sym(tmod, last_sym)
}

fn chk_unwrap_type_alias(ty: i64) -> i64 {
    if ty < 0 || g_chk_has_alias == 0 { return ty }
    var cur = ty
    var depth: i64 = 0
    while cur >= 0 && depth < 8 && g_n_kind[cur] == NK_TY_PATH {
        let last_sym: i64 = g_n_sym1[cur]
        if (sym_flags(last_sym) & (SYMF_PRIM_ANY | SYMF_SIMD)) != 0 { return cur }
        if chk_is_ambient_builtin_sym(last_sym) { return cur }
        let nid = chk_resolve_type_path_def(cur)
        if nid >= 0 && g_n_kind[nid] == NK_TYPE_ALIAS && g_n_i0[nid] >= 0 {
            cur = g_n_i0[nid]
            depth += 1
        } else {
            break
        }
    }
    cur
}

fn chk_ty_from_type_node(ty: i64) -> i64 {
    if ty < 0 { return TY_ANY }
    let t = chk_unwrap_type_alias(ty)
    let k: i64 = g_n_kind[t]
    if k == NK_TY_PATH {
        let last_sym: i64 = g_n_sym1[t]
        let fl = sym_flags(last_sym)
        if (fl & SYMF_PRIM_INT) != 0 { return TY_INT }
        if (fl & SYMF_PRIM_FLOAT) != 0 { return TY_FLOAT }
        if (fl & SYMF_PRIM_BOOL) != 0 { return TY_BOOL }
        if (fl & SYMF_PRIM_STR) != 0 { return TY_STR }
        if (fl & SYMF_SIMD) != 0 { return TY_SIMD }
        if chk_is_ambient_builtin_sym(last_sym) || (fl & SYMF_MOD_OWNED_RT) != 0 ||
            last_sym == CS_SELF_UPPER || last_sym == CS_NAMED_STUB {
            return TY_NAMED
        }
        let nid = chk_resolve_type_path_def(t)
        if nid >= 0 {
            let nk: i64 = g_n_kind[nid]
            if nk == NK_STRUCT || nk == NK_ENUM || nk == NK_TRAIT { return TY_NAMED }
        }
        return TY_ANY
    }
    if k == NK_TY_REF { return chk_ty_from_type_node(g_n_i1[t]) }
    if k == NK_TY_REFINED { return chk_ty_from_type_node(g_n_i0[t]) }
    if k == NK_TY_FN { return TY_FN }
    if k == NK_TY_SLICE || k == NK_TY_ARRAY { return TY_NAMED }
    if k == NK_TY_TUPLE { return if ast_clen(t) > 0 { TY_NAMED } else { TY_ANY } }
    TY_ANY
}

fn chk_tname_from_type_node(ty: i64) -> i64 {
    if ty < 0 { return 0 }
    let t = chk_unwrap_type_alias(ty)
    let k: i64 = g_n_kind[t]
    if k == NK_TY_PATH {
        let s: i64 = g_n_sym1[t]
        if s == CS_SELF_UPPER && g_cur_owner_sym > 0 { return g_cur_owner_sym }
        return s
    }
    if k == NK_TY_REF { return chk_tname_from_type_node(g_n_i1[t]) }
    if k == NK_TY_REFINED { return chk_tname_from_type_node(g_n_i0[t]) }
    if k == NK_TY_SLICE || k == NK_TY_ARRAY { return SYM_VEC }
    0
}

fn chk_tnode_from_type_node(ty: i64) -> i64 {
    if ty < 0 { return TNODE_NONE }
    let t = chk_unwrap_type_alias(ty)
    let k: i64 = g_n_kind[t]
    if k == NK_TY_REF { return chk_tnode_from_type_node(g_n_i1[t]) }
    if k == NK_TY_REFINED { return chk_tnode_from_type_node(g_n_i0[t]) }
    if k == NK_TY_TUPLE { return if ast_clen(t) > 0 { TNODE_TUPLE } else { TNODE_NONE } }
    if k == NK_TY_PATH {
        let last_sym: i64 = g_n_sym1[t]
        if last_sym == CS_SELF_UPPER && g_cur_owner_tnode != 0 { return g_cur_owner_tnode }
        if chk_is_ambient_builtin_sym(last_sym) { return 0 - last_sym - 100 }
        if (sym_flags(last_sym) & (SYMF_PRIM_ANY | SYMF_SIMD)) != 0 { return TNODE_NONE }
        let nid = chk_resolve_type_path_def(t)
        if nid >= 0 && (g_n_kind[nid] == NK_STRUCT || g_n_kind[nid] == NK_ENUM) {
            return nid + 1
        }
    }
    TNODE_NONE
}

fn chk_ity_from_sym(sym: i64) -> i64 {
    if sym <= 0 { return ITY_NONE }
    if sym == CS_U8 { return ITY_U8 }
    if sym == CS_I8 { return ITY_I8 }
    if sym == CS_U16 { return ITY_U16 }
    if sym == CS_I16 { return ITY_I16 }
    if sym == CS_U32 { return ITY_U32 }
    if sym == CS_I32 { return ITY_I32 }
    if sym == CS_U64 || sym == CS_USIZE { return ITY_U64 }
    ITY_NONE
}

fn chk_ity_from_type_node(ty: i64) -> i64 {
    if ty < 0 { return ITY_NONE }
    let t = chk_unwrap_type_alias(ty)
    let k: i64 = g_n_kind[t]
    if k == NK_TY_REF { return chk_ity_from_type_node(g_n_i1[t]) }
    if k == NK_TY_REFINED { return chk_ity_from_type_node(g_n_i0[t]) }
    if k == NK_TY_PATH { return chk_ity_from_sym(g_n_sym1[t]) }
    ITY_NONE
}

fn chk_ity_label(ity: i64) -> str {
    if ity == ITY_I8 { return "i8" }
    if ity == ITY_U8 { return "u8" }
    if ity == ITY_I16 { return "i16" }
    if ity == ITY_U16 { return "u16" }
    if ity == ITY_I32 { return "i32" }
    if ity == ITY_U32 { return "u32" }
    if ity == ITY_U64 { return "u64" }
    "i64"
}

@inline
fn chk_ity_is_unsigned(ity: i64) -> bool {
    ity == ITY_U8 || ity == ITY_U16 || ity == ITY_U32 || ity == ITY_U64
}

@inline
fn chk_ity_is_narrow(ity: i64) -> bool {
    ity >= ITY_I8 && ity <= ITY_U32
}

@inline
fn chk_ity_bits(ity: i64) -> i64 {
    if ity == ITY_I8 || ity == ITY_U8 { return 8 }
    if ity == ITY_I16 || ity == ITY_U16 { return 16 }
    if ity == ITY_I32 || ity == ITY_U32 { return 32 }
    64
}

@inline
fn chk_ity_narrow(v: i64, ity: i64) -> i64 {
    if ity == ITY_U8 { return v & 0xFF }
    if ity == ITY_U16 { return v & 0xFFFF }
    if ity == ITY_U32 { return v & 0xFFFFFFFF }
    if ity == ITY_I8 { return (v << 56) >> 56 }
    if ity == ITY_I16 { return (v << 48) >> 48 }
    if ity == ITY_I32 { return (v << 32) >> 32 }
    v
}

// Does value `v` (interpreted as `v_ity`, or untyped bare literal when `v_untyped != 0`)
// fit losslessly in integer type `dst_ity` without wrapping or sign flip?
fn chk_ity_val_fits(v: i64, v_ity: i64, v_untyped: i64, dst_ity: i64) -> bool {
    if dst_ity == ITY_U64 {
        if v_untyped != 0 || chk_ity_is_unsigned(v_ity) { return true }
        return v >= 0
    }
    if dst_ity == ITY_NONE {
        if v_ity == ITY_U64 { return v >= 0 }
        return true
    }
    if (v_untyped != 0 || v_ity == ITY_U64) && v < 0 { return false }
    if chk_ity_is_unsigned(dst_ity) && v < 0 { return false }
    v == chk_ity_narrow(v, dst_ity)
}

// Is casting `src_ity -> dst_ity` strictly value-preserving (injective and sign-preserving)?
fn chk_cast_is_widening(src_ity: i64, dst_ity: i64) -> bool {
    if src_ity == dst_ity { return true }
    let sb = chk_ity_bits(src_ity)
    let db = chk_ity_bits(dst_ity)
    let su = chk_ity_is_unsigned(src_ity)
    let du = chk_ity_is_unsigned(dst_ity)
    if su && db > sb { return true }
    if !su && !du && db > sb { return true }
    false
}

fn chk_refine_from_type_node(ty: i64) -> i64 {
    if ty < 0 { return -1 }
    let t = chk_unwrap_type_alias(ty)
    let k: i64 = g_n_kind[t]
    if k == NK_TY_REFINED { return t }
    if k == NK_TY_REF { return chk_refine_from_type_node(g_n_i1[t]) }
    -1
}

fn chk_tup_encode_elem(ety: i64, etnode: i64, etup: i64, mut sb: StringBuilder) {
    if ety == TY_INT { sb.push_byte(105); return }
    if ety == TY_FLOAT { sb.push_byte(102); return }
    if ety == TY_BOOL { sb.push_byte(98); return }
    if ety == TY_STR { sb.push_byte(115); return }
    if ety == TY_FN { sb.push_str("fn"); return }
    if ety == TY_SIMD { sb.push_byte(118); return }
    if ety == TY_NAMED {
        if etup > 0 { sb.push_str(sym_str(etup)); return }
        if etnode != 0 {
            sb.push_byte(110)
            sb.push_i64(etnode)
            return
        }
        sb.push_str("n0")
        return
    }
    sb.push_byte(63)
}

fn chk_tup_from_type_node(ty: i64) -> i64 {
    if ty < 0 { return 0 }
    let t = chk_unwrap_type_alias(ty)
    let k: i64 = g_n_kind[t]
    if k == NK_TY_REF { return chk_tup_from_type_node(g_n_i1[t]) }
    if k == NK_TY_REFINED { return chk_tup_from_type_node(g_n_i0[t]) }
    if k != NK_TY_TUPLE { return 0 }
    let n = ast_clen(t)
    if n == 0 { return 0 }
    var sb = StringBuilder.with_capacity(n * 4 + 2)
    sb.push_byte(40)
    var i: i64 = 0
    while i < n {
        if i > 0 { sb.push_byte(44) }
        let et = ast_child(t, i)
        chk_tup_encode_elem(chk_ty_from_type_node(et), chk_tnode_from_type_node(et), chk_tup_from_type_node(et), mut sb)
        i += 1
    }
    sb.push_byte(41)
    sym_intern_str(sb.finish())
}

fn chk_tup_scan_elem_end(s: str, pos: i64, end_pos: i64) -> i64 {
    var i = pos
    var depth: i64 = 0
    while i < end_pos {
        let c = str.byte_at(s, i)
        if c == 40 { depth += 1 }
        else if c == 41 { depth -= 1 }
        else if c == 44 && depth == 0 { return i }
        i += 1
    }
    end_pos
}

fn chk_tup_elem_slice(ts: str, idx: i64) -> str {
    let n = str.len(ts)
    if n < 2 || idx < 0 || str.byte_at(ts, 0) != 40 || str.byte_at(ts, n - 1) != 41 { return "" }
    var p: i64 = 1
    let end_p = n - 1
    var cur: i64 = 0
    while p < end_p {
        let ep = chk_tup_scan_elem_end(ts, p, end_p)
        if cur == idx { return str.slice(ts, p, ep) }
        cur += 1
        p = ep + 1
    }
    ""
}

fn chk_tup_arity(ts: str) -> i64 {
    let n = str.len(ts)
    if n < 2 || str.byte_at(ts, 0) != 40 || str.byte_at(ts, n - 1) != 41 { return 0 }
    if n == 2 { return 0 }
    var p: i64 = 1
    let end_p = n - 1
    var cnt: i64 = 0
    while p < end_p {
        let ep = chk_tup_scan_elem_end(ts, p, end_p)
        cnt += 1
        p = ep + 1
    }
    cnt
}

fn chk_tnodes_same(a: i64, b: i64) -> bool {
    if a == b { return true }
    if a >= 1 && b >= 1 {
        let na = a - 1
        let nb = b - 1
        if g_n_kind[na] == g_n_kind[nb] && g_n_sym0[na] == g_n_sym0[nb] {
            let ma: i64 = g_n_mod[na]
            let mb: i64 = g_n_mod[nb]
            if ma >= 0 && mb >= 0 && ma != mb {
                let fa = g_mod_fpath.get(ma)
                let fb = g_mod_fpath.get(mb)
                if str.len(fa) > 0 && str.len(fb) > 0 {
                    if str.eq(fa, fb) { return true }
                    if str.ends_with(fa, str.concat("/", fb)) || str.ends_with(fb, str.concat("/", fa)) {
                        return true
                    }
                }
                let ha = g_mod_src_hash.get(ma)
                let hb = g_mod_src_hash.get(mb)
                if str.len(ha) > 0 && str.eq(ha, hb) { return true }
            }
        }
    }
    false
}

fn chk_tup_str_compat(a: str, b: str) -> bool {
    if str.eq(a, b) { return true }
    let na = str.len(a)
    let nb = str.len(b)
    if na < 2 || nb < 2 || str.byte_at(a, 0) != 40 || str.byte_at(b, 0) != 40 { return true }
    var pa: i64 = 1
    var pb: i64 = 1
    let ea = na - 1
    let eb = nb - 1
    while pa < ea && pb < eb {
        let ena = chk_tup_scan_elem_end(a, pa, ea)
        let enb = chk_tup_scan_elem_end(b, pb, eb)
        let ta = str.slice(a, pa, ena)
        let tb = str.slice(b, pb, enb)
        if !str.eq(ta, "?") && !str.eq(tb, "?") && !str.eq(ta, tb) {
            let ca = if str.len(ta) > 0 { str.byte_at(ta, 0) } else { 0 }
            let cb = if str.len(tb) > 0 { str.byte_at(tb, 0) } else { 0 }
            if ca == 40 && cb == 40 {
                if !chk_tup_str_compat(ta, tb) { return false }
            } else if ca == 40 {
                if !str.eq(tb, "n0") { return false }
            } else if cb == 40 {
                if !str.eq(ta, "n0") { return false }
            } else if ca == 110 && cb == 110 {
                if !str.eq(ta, "n0") && !str.eq(tb, "n0") {
                    let tna = chk_tup_elem_tnode(ta)
                    let tnb = chk_tup_elem_tnode(tb)
                    if !chk_tnodes_same(tna, tnb) { return false }
                }
            } else {
                return false
            }
        }
        pa = ena + 1
        pb = enb + 1
    }
    pa >= ea && pb >= eb
}

@inline
fn chk_tup_compat(exp_tup: i64, act_tup: i64) -> bool {
    if exp_tup == 0 || act_tup == 0 || exp_tup == act_tup { return true }
    chk_tup_str_compat(sym_str(exp_tup), sym_str(act_tup))
}

fn chk_tup_elem_ty(tok: str) -> i64 {
    let n = str.len(tok)
    if n == 0 { return TY_ANY }
    let c = str.byte_at(tok, 0)
    if c == 105 && n == 1 { return TY_INT }
    if c == 102 && n == 1 { return TY_FLOAT }
    if c == 98 && n == 1 { return TY_BOOL }
    if c == 115 && n == 1 { return TY_STR }
    if c == 118 && n == 1 { return TY_SIMD }
    if c == 102 && str.eq(tok, "fn") { return TY_FN }
    if c == 40 || c == 110 { return TY_NAMED }
    TY_ANY
}

fn chk_tup_elem_tnode(tok: str) -> i64 {
    let n = str.len(tok)
    if n == 0 { return TNODE_NONE }
    let c = str.byte_at(tok, 0)
    if c == 40 { return TNODE_TUPLE }
    if c == 110 && n > 1 { return str.parse_i64_or(str.slice(tok, 1, n), 0) }
    TNODE_NONE
}

fn chk_tup_elem_tup(tok: str) -> i64 {
    if str.len(tok) >= 2 && str.byte_at(tok, 0) == 40 { return sym_intern_str(tok) }
    0
}

fn chk_tup_elem_tname(tok: str) -> i64 {
    let tn = chk_tup_elem_tnode(tok)
    if tn >= 1 { return g_n_sym0[tn - 1] }
    if tn <= -101 { return 0 - tn - 100 }
    0
}

fn chk_tup_tok_label(tok: str) -> str {
    let n = str.len(tok)
    if n == 0 || str.eq(tok, "?") { return "unknown" }
    let c = str.byte_at(tok, 0)
    if c == 105 && n == 1 { return "i64" }
    if c == 102 && n == 1 { return "f64" }
    if c == 98 && n == 1 { return "bool" }
    if c == 115 && n == 1 { return "str" }
    if c == 118 && n == 1 { return "simd" }
    if str.eq(tok, "fn") { return "fn" }
    if c == 40 { return chk_tup_str_label(tok) }
    if c == 110 && n > 1 {
        let tn = str.parse_i64_or(str.slice(tok, 1, n), 0)
        if tn >= 1 { return sym_str(g_n_sym0[tn - 1]) }
        if tn <= -101 { return sym_str(0 - tn - 100) }
        return "struct/container"
    }
    "unknown"
}

fn chk_tup_str_label(s: str) -> str {
    let n = str.len(s)
    if n < 2 || str.byte_at(s, 0) != 40 || str.byte_at(s, n - 1) != 41 { return "tuple" }
    var sb = StringBuilder.with_capacity(n * 4)
    sb.push_byte(40)
    var p: i64 = 1
    let end_p = n - 1
    var first = true
    while p < end_p {
        let ep = chk_tup_scan_elem_end(s, p, end_p)
        if !first { sb.push_str(", ") }
        first = false
        sb.push_str(chk_tup_tok_label(str.slice(s, p, ep)))
        p = ep + 1
    }
    sb.push_byte(41)
    sb.finish()
}

fn chk_tup_label(tup_sig: i64) -> str {
    if tup_sig <= 0 { return "tuple" }
    chk_tup_str_label(sym_str(tup_sig))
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

fn chk_type_label_full(ty: i64, tnode: i64, tup: i64) -> str {
    if ty == TY_NAMED {
        if tup > 0 { return chk_tup_label(tup) }
        if tnode >= 1 { return sym_str(g_n_sym0[tnode - 1]) }
        if tnode <= -101 { return sym_str(0 - tnode - 100) }
        if tnode == TNODE_TUPLE { return "tuple" }
    }
    chk_ty_label(ty)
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
    if k == NK_TY_REFINED {
        let base_ty: i64 = g_n_i0[ty]
        let pred: i64 = g_n_i1[ty]
        let bsym: i64 = g_n_sym0[ty]
        check_type_node(base_ty)
        if pred >= 0 {
            let mark = g_loc_flags.len()
            let saved_tail = g_chk_checking_tail
            g_chk_checking_tail = 0
            loc_push_full(
                bsym, 0, 0, 0, 0, 0,
                chk_ty_from_type_node(base_ty),
                chk_tname_from_type_node(base_ty),
                chk_tnode_from_type_node(base_ty),
                chk_tup_from_type_node(base_ty),
                chk_ity_from_type_node(base_ty),
                -1
            )
            let pty = check_expr(pred, false)
            g_chk_checking_tail = saved_tail
            loc_truncate(mark)
            if pty != TY_ANY && pty != TY_BOOL {
                diag_error(
                    "type_mismatch",
                    str.concat("refinement predicate must be `bool`, found `", str.concat(chk_ty_label(pty), "`")),
                    g_n_start[pred], g_n_end[pred], ""
                )
            }
        }
        return
    }
    if k == NK_TY_SLICE || k == NK_TY_ARRAY { check_type_node(g_n_i0[ty]); return }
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
    if tsym == CS_SELF_UPPER && g_cur_owner_tnode >= 1 && g_n_kind[g_cur_owner_tnode - 1] == NK_STRUCT {
        return g_cur_owner_tnode - 1
    }
    let sym = mod_resolve_local_sym(g_cur_mod, tsym)
    if sym >= 0 && g_n_kind[sym] == NK_STRUCT { return sym }
    if sym >= 0 && g_n_kind[sym] == NK_TYPE_ALIAS && g_n_i0[sym] >= 0 {
        let tn = chk_tnode_from_type_node(g_n_i0[sym])
        if tn >= 1 && g_n_kind[tn - 1] == NK_STRUCT { return tn - 1 }
    }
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

fn chk_resolve_struct_lit(e: i64) -> i64 {
    let ssym: i64 = g_n_sym0[e]
    let ms: i64 = g_n_sym1[e]
    if ms > 0 {
        let tmod = mod_resolve_alias_sym(g_cur_mod, ms)
        if tmod >= 0 {
            let nid = mod_resolve_member_sym(tmod, ssym)
            if nid >= 0 && g_n_kind[nid] == NK_STRUCT { return nid }
        }
        return -1
    }
    chk_resolve_struct_node(ssym)
}

fn chk_resolve_enum_node(tsym: i64) -> i64 {
    if tsym <= 0 { return -1 }
    if tsym == CS_SELF_UPPER && g_cur_owner_tnode >= 1 && g_n_kind[g_cur_owner_tnode - 1] == NK_ENUM {
        return g_cur_owner_tnode - 1
    }
    let sym = mod_resolve_local_sym(g_cur_mod, tsym)
    if sym >= 0 && g_n_kind[sym] == NK_ENUM { return sym }
    if sym >= 0 && g_n_kind[sym] == NK_TYPE_ALIAS && g_n_i0[sym] >= 0 {
        let tn = chk_tnode_from_type_node(g_n_i0[sym])
        if tn >= 1 && g_n_kind[tn - 1] == NK_ENUM { return tn - 1 }
    }
    -1
}

fn chk_find_enum_variant(en_node: i64, vsym: i64) -> i64 {
    if en_node < 0 || g_n_kind[en_node] != NK_ENUM || vsym <= 0 { return -1 }
    let n = ast_clen(en_node)
    var i: i64 = 0
    while i < n {
        let v = ast_child(en_node, i)
        if g_n_kind[v] == NK_VARIANT && g_n_sym0[v] == vsym { return v }
        i += 1
    }
    -1
}

@inline
fn chk_is_var_ambig(mid: i64, vsym: i64) -> bool {
    g_var_ambig.contains((mid << 32) | (vsym & 0xFFFFFFFF))
}

fn chk_find_struct_field(snode: i64, fsym: i64) -> i64 {
    if snode < 0 || (g_n_kind[snode] != NK_STRUCT && g_n_kind[snode] != NK_VARIANT) { return -1 }
    let n = ast_clen(snode)
    var i: i64 = 0
    while i < n {
        let f = ast_child(snode, i)
        if g_n_kind[f] == NK_FIELD && g_n_sym0[f] == fsym { return f }
        i += 1
    }
    -1
}

fn chk_impl_method_by_tnode(tnode: i64, msym: i64) -> i64 {
    if tnode < 1 || msym <= 0 { return -1 }
    let owner = tnode - 1
    let pair = sym_concat_dot(g_n_sym0[owner], msym)
    g_impl_fn.get_or((g_n_mod[owner] << 32) | (pair & 0xFFFFFFFF), -1)
}

fn chk_impl_method(tsym: i64, msym: i64) -> i64 {
    var owner = chk_resolve_struct_node(tsym)
    if owner < 0 { owner = chk_resolve_enum_node(tsym) }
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
// Unified Modular Provenance, Ownership, Copy-Struct & Arena Safety Helpers
// ---------------------------------------------------------------------------
fn prov_has(pset: i64, orig: i64) -> bool {
    if pset == 0 || orig <= 0 { return false }
    if pset > 0 { return pset == orig }
    let s = g_chk_str_pool.get(0 - pset - 1)
    let hay = str.concat(",", str.concat(s, ","))
    let ned = str.concat(",", str.concat(str.from_i64(orig), ","))
    str.find(hay, ned) >= 0
}

fn prov_add(pset: i64, orig: i64) -> i64 {
    if orig <= 0 { return pset }
    if pset == 0 { return orig }
    if pset == orig { return pset }
    if prov_has(pset, orig) { return pset }
    if pset > 0 {
        return chk_pool_put(str.concat(str.from_i64(pset), str.concat(",", str.from_i64(orig))))
    }
    chk_pool_put(str.concat(g_chk_str_pool.get(0 - pset - 1), str.concat(",", str.from_i64(orig))))
}

fn prov_union(a: i64, b: i64) -> i64 {
    if a == 0 { return b }
    if b == 0 || a == b { return a }
    if b > 0 { return prov_add(a, b) }
    if a > 0 { return prov_add(b, a) }
    var res = a
    let parts = str.split(g_chk_str_pool.get(0 - b - 1), ",")
    var i: i64 = 0
    while i < parts.len() {
        let v = str.parse_i64_or(parts.get(i), 0)
        if v > 0 { res = prov_add(res, v) }
        i += 1
    }
    res
}

fn prov_escape_inner_locals(pset: i64, mark: i64) -> i64 {
    if pset == 0 { return 0 }
    if pset > 0 {
        if pset <= PROV_SLOT_MAX && (pset - 1) >= mark {
            let slot = pset - 1
            if slot < g_loc_sym.len() { g_chk_last_escaped_name = sym_str(g_loc_sym[slot]) }
            return PROV_ESCAPED_LOC
        }
        return pset
    }
    let parts = str.split(g_chk_str_pool.get(0 - pset - 1), ",")
    var res: i64 = 0
    var i: i64 = 0
    while i < parts.len() {
        let v = str.parse_i64_or(parts.get(i), 0)
        if v > 0 && v <= PROV_SLOT_MAX && (v - 1) >= mark {
            let slot = v - 1
            if slot < g_loc_sym.len() { g_chk_last_escaped_name = sym_str(g_loc_sym[slot]) }
            res = prov_add(res, PROV_ESCAPED_LOC)
        } else if v > 0 {
            res = prov_add(res, v)
        }
        i += 1
    }
    res
}

fn prov_to_borrow_projs(pset: i64) -> i64 {
    if pset == 0 { return 0 }
    if pset > 0 {
        if pset <= PROV_SLOT_MAX {
            let slot = pset - 1
            if slot >= 0 && slot < g_loc_sym.len() {
                if (g_loc_flags[slot] & LF_REF) != 0 && g_loc_borrow[slot] != 0 {
                    return g_loc_borrow[slot]
                }
                return g_loc_sym[slot]
            }
        }
        return 0
    }
    var sb = StringBuilder.with_capacity(32)
    let parts = str.split(g_chk_str_pool.get(0 - pset - 1), ",")
    var i: i64 = 0
    while i < parts.len() {
        let v = str.parse_i64_or(parts.get(i), 0)
        if v > 0 && v <= PROV_SLOT_MAX {
            let slot = v - 1
            if slot >= 0 && slot < g_loc_sym.len() {
                let s = if (g_loc_flags[slot] & LF_REF) != 0 && g_loc_borrow[slot] != 0 {
                    chk_pool_str(g_loc_borrow[slot])
                } else {
                    sym_str(g_loc_sym[slot])
                }
                if str.len(s) > 0 {
                    if sb.len() > 0 { sb.push_byte(44) }
                    sb.push_str(s)
                }
            }
        }
        i += 1
    }
    let out = sb.finish()
    if str.len(out) == 0 { return 0 }
    chk_pool_put(out)
}

fn chk_is_droppable_builtin_sym(sym: i64) -> bool {
    if sym <= 0 { return false }
    if sym == SYM_VEC || sym == SYM_BYTES || sym == SYM_STRVEC || sym == SYM_SB || sym == SYM_ARENA {
        return true
    }
    let s = sym_str(sym)
    str.eq(s, "HashMap") || str.eq(s, "HashSet") || str.eq(s, "StrMap") ||
        str.eq(s, "BitSet") || str.eq(s, "Deque") || str.eq(s, "Heap") ||
        str.eq(s, "Dict") || str.eq(s, "Html") || str.eq(s, "UiNode") ||
        str.eq(s, "HttpServer") || str.eq(s, "HttpResponse") || str.eq(s, "HttpClientResp") ||
        str.eq(s, "JsonDoc") || str.eq(s, "JsonBuilder") || str.eq(s, "Rng") ||
        str.eq(s, "Atomic") || str.eq(s, "Mutex") || str.eq(s, "Regex") ||
        str.eq(s, "Cli") || str.eq(s, "EventLoop")
}

fn chk_is_len_container_sym(sym: i64) -> bool {
    if sym <= 0 { return false }
    if sym == SYM_VEC || sym == SYM_BYTES || sym == SYM_STRVEC || sym == SYM_SB { return true }
    let s = sym_str(sym)
    str.eq(s, "HashMap") || str.eq(s, "HashSet") || str.eq(s, "StrMap") ||
        str.eq(s, "BitSet") || str.eq(s, "Deque") || str.eq(s, "Heap") ||
        str.eq(s, "Dict") || str.eq(s, "str")
}

fn chk_is_builtin_len_call(e: i64) -> bool {
    if e < 0 || g_n_kind[e] != NK_METHOD_CALL || g_n_sym0[e] != SYM_LEN { return false }
    let r: i64 = g_n_i0[e]
    let cl = ast_clen(e)
    if cl == 1 {
        return r >= 0 && g_n_kind[r] == NK_PATH && loc_find_sym(g_n_sym0[r]) < 0 &&
            mod_resolve_alias_sym(g_cur_mod, g_n_sym0[r]) == g_chk_mod_std_str
    }
    if cl != 0 || r < 0 { return false }
    let rk: i64 = g_n_kind[r]
    if rk == NK_LIT_STR || rk == NK_LIT_CSTR || rk == NK_INTERP_STR || rk == NK_LIT_BSTR || rk == NK_ARRAY_LIT {
        return true
    }
    if rk == NK_PATH {
        let idx = loc_find_sym(g_n_sym0[r])
        if idx >= 0 {
            if g_loc_ty[idx] == TY_STR { return true }
            if chk_is_len_container_sym(g_loc_tname[idx]) { return true }
            return false
        }
        let gsym = mod_resolve_local_sym(g_cur_mod, g_n_sym0[r])
        if gsym >= 0 && (g_n_kind[gsym] == NK_STATIC || g_n_kind[gsym] == NK_CONST) {
            let gk = (g_res_mod << 32) | (g_res_sym & 0xFFFFFFFF)
            if g_global_ty.get_or(gk, TY_ANY) == TY_STR { return true }
            return chk_is_len_container_sym(g_global_tn.get_or(gk, 0))
        }
        return false
    }
    let rt = chk_infer_expr_ty(r)
    if rt == TY_STR { return true }
    chk_is_len_container_sym(chk_infer_expr_tname(r))
}

fn chk_is_droppable_type(ty: i64, tname: i64, tnode: i64) -> bool {
    if tnode >= 1 && g_n_kind[tnode - 1] == NK_STRUCT {
        if g_struct_has_drop.contains(tnode - 1) { return true }
    }
    if tnode <= -101 { return chk_is_droppable_builtin_sym(0 - tnode - 100) }
    if ty == TY_NAMED && tname > 0 { return chk_is_droppable_builtin_sym(tname) }
    false
}

fn chk_is_noncopy_type(ty: i64, tname: i64, tnode: i64, tup: i64) -> bool {
    if ty == TY_INT || ty == TY_FLOAT || ty == TY_BOOL || ty == TY_SIMD || ty == TY_ANY { return false }
    if ty == TY_STR { return true }
    if ty == TY_FN { return false }
    if tnode >= 1 {
        let def = tnode - 1
        let dk: i64 = g_n_kind[def]
        if dk == NK_STRUCT {
            return !g_struct_is_copy.contains(def)
        }
        if dk == NK_ENUM {
            return g_enum_has_payload.contains(def)
        }
        return false
    }
    if tnode <= -101 {
        return chk_is_droppable_builtin_sym(0 - tnode - 100)
    }
    if tnode == TNODE_TUPLE || tup > 0 {
        return true
    }
    if tname > 0 && chk_is_droppable_builtin_sym(tname) { return true }
    if ty == TY_NAMED && tnode == 0 { return true }
    false
}

fn chk_is_arena_alloc_type(ty: i64, tname: i64, tnode: i64, tup: i64) -> bool {
    if ty == TY_INT || ty == TY_FLOAT || ty == TY_BOOL || ty == TY_SIMD || ty == TY_STR || ty == TY_ANY {
        return false
    }
    if ty == TY_FN { return true }
    if tnode >= 1 {
        let def = tnode - 1
        let dk: i64 = g_n_kind[def]
        if dk == NK_STRUCT {
            return !g_struct_has_drop.contains(def) && !chk_is_droppable_builtin_sym(g_n_sym0[def])
        }
        if dk == NK_ENUM {
            return g_enum_has_payload.contains(def)
        }
        return false
    }
    if tnode == TNODE_TUPLE || tup > 0 { return true }
    false
}

fn chk_is_copy_type_node(ty_n: i64) -> bool {
    if ty_n < 0 { return true }
    let t = chk_unwrap_type_alias(ty_n)
    let k: i64 = g_n_kind[t]
    if k == NK_TY_REF || k == NK_TY_FN || k == NK_TY_SLICE { return false }
    if k == NK_TY_REFINED { return chk_is_copy_type_node(g_n_i0[t]) }
    if k == NK_TY_UNIT || k == NK_TY_NEVER { return true }
    let ty = chk_ty_from_type_node(t)
    if ty == TY_INT || ty == TY_FLOAT || ty == TY_BOOL || ty == TY_SIMD { return true }
    if ty == TY_STR { return false }
    let tn = chk_tnode_from_type_node(t)
    if tn >= 1 {
        let def = tn - 1
        if g_n_kind[def] == NK_STRUCT { return g_struct_is_copy.contains(def) }
        if g_n_kind[def] == NK_ENUM { return !g_enum_has_payload.contains(def) }
    }
    false
}

fn chk_expr_is_static_str(e: i64) -> bool {
    if e < 0 { return false }
    let k: i64 = g_n_kind[e]
    k == NK_LIT_STR || k == NK_LIT_CSTR || k == NK_LIT_TAGSTR
}

fn chk_expr_may_mutate(e: i64) -> bool {
    if e < 0 { return false }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT || k == NK_LIT_FLOAT || k == NK_LIT_BOOL || k == NK_LIT_CHAR ||
        k == NK_LIT_BYTE || k == NK_LIT_STR || k == NK_LIT_CSTR || k == NK_LIT_BSTR ||
        k == NK_LIT_TAGSTR || k == NK_PATH
    {
        return false
    }
    if k == NK_ASSIGN { return true }
    if k == NK_BINARY {
        return chk_expr_may_mutate(g_n_i1[e]) || chk_expr_may_mutate(g_n_i2[e])
    }
    if k == NK_UNARY {
        return g_n_i0[e] == UOP_MUT || g_n_i0[e] == UOP_TAKE || chk_expr_may_mutate(g_n_i1[e])
    }
    if k == NK_FIELD_ACCESS || k == NK_CAST || k == NK_IS || k == NK_TRY || k == NK_COMPTIME {
        return chk_expr_may_mutate(g_n_i0[e])
    }
    if k == NK_INDEX || k == NK_RANGE {
        return chk_expr_may_mutate(g_n_i0[e]) || chk_expr_may_mutate(g_n_i1[e])
    }
    if k == NK_BLOCK {
        if ast_clen(e) > 0 { return true }
        return chk_expr_may_mutate(g_n_i0[e])
    }
    if k == NK_METHOD_CALL {
        let mfl = sym_flags(g_n_sym0[e])
        if (mfl & SYMF_MUTATING_MTH) != 0 { return true }
        if chk_expr_may_mutate(g_n_i0[e]) { return true }
        var i: i64 = 0
        while i < ast_clen(e) {
            let a = ast_child(e, i)
            if g_n_i1[a] != PM_READ || chk_expr_may_mutate(g_n_i0[a]) { return true }
            i += 1
        }
        return false
    }
    if k == NK_CALL {
        var i: i64 = 0
        while i < ast_clen(e) {
            let a = ast_child(e, i)
            if g_n_i1[a] != PM_READ || chk_expr_may_mutate(g_n_i0[a]) { return true }
            i += 1
        }
        return false
    }
    true
}

// Resolve declared provenance for a function signature `fn_node`.
// When `in_cur_fn` is true, maps names into current function's `slot + 1` origins and validates them;
// also sets `g_cur_fn_ret_allows_static` and `g_cur_fn_ret_has_prov`.
fn chk_setup_cur_fn_ret_prov(f: i64) {
    g_cur_fn_ret_prov = 0
    g_cur_fn_ret_allows_static = 0
    g_cur_fn_ret_has_prov = 0
    let rty: i64 = g_n_i1[f]
    if rty < 0 { return }
    let is_ref = g_n_kind[rty] == NK_TY_REF
    let psym = ast_ty_prov_sym(rty)
    if psym > 0 {
        g_cur_fn_ret_has_prov = 1
        let parts = str.split(sym_str(psym), ",")
        var i: i64 = 0
        while i < parts.len() {
            let raw = str.trim(parts.get(i))
            if str.len(raw) > 0 {
                if str.eq(raw, "static") {
                    g_cur_fn_ret_allows_static = 1
                } else {
                    let tsym = sym_intern_str(raw)
                    let idx = loc_find_sym(tsym)
                    if idx < 0 || (g_loc_flags[idx] & LF_PARAM) == 0 {
                        diag_error(
                            "invalid_provenance",
                            str.concat("provenance `of(", str.concat(raw, ")` does not match any parameter of this function")),
                            g_n_start[rty], g_n_end[rty],
                            "list borrowing parameter names (e.g. `of(self)` or `of(a, b)`) or `of(static)`"
                        )
                    } else if (g_loc_flags[idx] & LF_TAKE_PARAM) != 0 {
                        diag_error(
                            "invalid_provenance",
                            str.concat("cannot return borrow `of(", str.concat(raw, ")` from consuming `take` parameter")),
                            g_n_start[rty], g_n_end[rty],
                            "borrow the parameter instead of using `take`, or return an owned value"
                        )
                    } else {
                        g_cur_fn_ret_prov = prov_add(g_cur_fn_ret_prov, idx + 1)
                    }
                }
            }
            i += 1
        }
        return
    }
    if !is_ref { return }
    // Elided `-> ref T`: apply single-source elision rules (self, then ref params, then borrowing params)
    g_cur_fn_ret_has_prov = 1
    let n = ast_clen(f)
    var i: i64 = 0
    while i < n {
        let ch = ast_child(f, i)
        if g_n_kind[ch] == NK_PARAM && g_n_i2[ch] != 0 {
            if g_n_i0[ch] != PM_TAKE {
                let sidx = loc_find_sym(g_n_sym0[ch])
                if sidx >= 0 { g_cur_fn_ret_prov = prov_add(0, sidx + 1) }
            }
            return
        }
        i += 1
    }
    var ref_prov: i64 = 0
    var borrow_prov: i64 = 0
    i = 0
    while i < n {
        let ch = ast_child(f, i)
        if g_n_kind[ch] == NK_PARAM && g_n_i0[ch] != PM_TAKE {
            let pidx = loc_find_sym(g_n_sym0[ch])
            if pidx >= 0 {
                let pty: i64 = g_n_i1[ch]
                if (pty >= 0 && g_n_kind[pty] == NK_TY_REF) || g_n_i0[ch] == PM_MUT {
                    ref_prov = prov_add(ref_prov, pidx + 1)
                }
                borrow_prov = prov_add(borrow_prov, pidx + 1)
            }
        }
        i += 1
    }
    if ref_prov != 0 { g_cur_fn_ret_prov = ref_prov }
    else { g_cur_fn_ret_prov = borrow_prov }
}

// Compute the caller-side provenance origin contributed by actual argument `arg_e` with `arg_prov`.
fn chk_arg_borrow_origin(arg_e: i64, arg_prov: i64) -> i64 {
    if arg_e < 0 { return arg_prov }
    if chk_expr_is_static_str(arg_e) { return PROV_STATIC_REF }
    var res = arg_prov
    let rsym = root_place_sym(arg_e)
    if rsym > 0 {
        let idx = loc_find_sym(rsym)
        if idx >= 0 {
            if (g_loc_flags[idx] & (LF_REF | LF_BORROWED)) != 0 {
                if g_loc_prov[idx] != 0 { res = prov_union(res, g_loc_prov[idx]) }
                else { res = prov_add(res, idx + 1) }
            } else {
                res = prov_add(res, idx + 1)
            }
            return res
        }
        let gsym = mod_resolve_local_sym(g_cur_mod, rsym)
        if gsym >= 0 && (g_n_kind[gsym] == NK_STATIC || g_n_kind[gsym] == NK_CONST) {
            if res == PROV_STATIC_OWN || res == PROV_STATIC_REF { return res }
            return prov_add(res, PROV_STATIC_REF)
        }
    }
    if res != 0 { return res }
    PROV_TEMP
}

// Substitute callee `fn_node`'s signature provenance (`of(...)` or elided `-> ref T`)
// with caller actual arguments stored in `g_call_arg_provs[arg_base .. arg_base + nargs]`.
fn chk_call_subst_ret_prov(fn_node: i64, call_e: i64, recv_e: i64, recv_prov: i64, arg_base: i64, nargs: i64) -> i64 {
    if fn_node < 0 { return 0 }
    let rty: i64 = g_n_i1[fn_node]
    if rty < 0 { return 0 }
    let is_ref = g_n_kind[rty] == NK_TY_REF
    let psym = ast_ty_prov_sym(rty)
    if psym <= 0 && !is_ref { return 0 }

    var res: i64 = 0
    if psym > 0 {
        let parts = str.split(sym_str(psym), ",")
        var pi: i64 = 0
        while pi < parts.len() {
            let raw = str.trim(parts.get(pi))
            if str.len(raw) > 0 {
                if str.eq(raw, "static") {
                    res = prov_add(res, PROV_STATIC_REF)
                } else {
                    let tsym = sym_intern_str(raw)
                    var p_idx: i64 = 0
                    var has_self = false
                    var fi: i64 = 0
                    let fcl = ast_clen(fn_node)
                    while fi < fcl {
                        let ch = ast_child(fn_node, fi)
                        if g_n_kind[ch] == NK_PARAM {
                            if p_idx == 0 && g_n_i2[ch] != 0 && recv_e >= 0 {
                                has_self = true
                                if g_n_sym0[ch] == tsym || str.eq(raw, "self") {
                                    res = prov_union(res, chk_arg_borrow_origin(recv_e, recv_prov))
                                    break
                                }
                            } else if g_n_sym0[ch] == tsym {
                                let ai = if has_self { p_idx - 1 } else { p_idx }
                                if ai >= 0 && ai < nargs {
                                    let ae: i64 = g_n_i0[ast_child(call_e, ai)]
                                    res = prov_union(res, chk_arg_borrow_origin(ae, g_call_arg_provs[arg_base + ai]))
                                }
                                break
                            }
                            p_idx += 1
                        }
                        fi += 1
                    }
                }
            }
            pi += 1
        }
        return res
    }
    // Elided `-> ref T`: mirror elision rules
    let fcl = ast_clen(fn_node)
    var p_idx: i64 = 0
    var has_self = false
    var fi: i64 = 0
    while fi < fcl {
        let ch = ast_child(fn_node, fi)
        if g_n_kind[ch] == NK_PARAM {
            if p_idx == 0 && g_n_i2[ch] != 0 && recv_e >= 0 {
                if g_n_i0[ch] != PM_TAKE {
                    return chk_arg_borrow_origin(recv_e, recv_prov)
                }
                return 0
            }
            break
        }
        fi += 1
    }
    var ref_res: i64 = 0
    var all_res: i64 = 0
    p_idx = 0
    fi = 0
    while fi < fcl {
        let ch = ast_child(fn_node, fi)
        if g_n_kind[ch] == NK_PARAM {
            if p_idx == 0 && g_n_i2[ch] != 0 && recv_e >= 0 {
                has_self = true
            } else if g_n_i0[ch] != PM_TAKE {
                let ai = if has_self { p_idx - 1 } else { p_idx }
                if ai >= 0 && ai < nargs {
                    let ae: i64 = g_n_i0[ast_child(call_e, ai)]
                    let ao = chk_arg_borrow_origin(ae, g_call_arg_provs[arg_base + ai])
                    let pty: i64 = g_n_i1[ch]
                    if (pty >= 0 && g_n_kind[pty] == NK_TY_REF) || g_n_i0[ch] == PM_MUT {
                        ref_res = prov_union(ref_res, ao)
                    }
                    all_res = prov_union(all_res, ao)
                }
            }
            p_idx += 1
        }
        fi += 1
    }
    if ref_res != 0 { return ref_res }
    all_res
}

fn check_take_source(aval: i64, st: i64, en: i64) {
    if aval < 0 { return }
    let k: i64 = g_n_kind[aval]
    if k == NK_UNARY && g_n_i0[aval] == UOP_TAKE {
        check_take_source(g_n_i1[aval], st, en)
        return
    }
    if k == NK_PATH {
        let nsym: i64 = g_n_sym0[aval]
        let idx = loc_find_sym(nsym)
        if idx >= 0 {
            let fl: i64 = g_loc_flags[idx]
            let is_nc = chk_is_noncopy_type(g_loc_ty[idx], g_loc_tname[idx], g_loc_tnode[idx], g_loc_tup[idx])
            if (fl & LF_REF) != 0 {
                diag_error(
                    "cannot_move_borrowed",
                    str.concat("cannot move out of borrowed reference `", str.concat(sym_str(nsym), "`")),
                    st, en,
                    "pass an owned value or clone explicitly"
                )
            } else if is_nc && (fl & LF_PARAM) != 0 && (fl & LF_TAKE_PARAM) == 0 {
                diag_error(
                    "cannot_move_borrowed",
                    str.concat("cannot move out of borrowed parameter `", str.concat(sym_str(nsym), "`")),
                    st, en,
                    "declare the parameter with `take` to transfer ownership"
                )
            } else if is_nc && (fl & LF_BORROWED) != 0 {
                diag_error(
                    "cannot_move_borrowed",
                    str.concat("cannot move out of borrowed alias `", str.concat(sym_str(nsym), "`")),
                    st, en,
                    "move the owning binding with `take` or clone explicitly"
                )
            }
        }
        return
    }
    if k == NK_FIELD_ACCESS && g_cur_fn_is_drop == 0 {
        let rsym = root_place_sym(aval)
        if rsym > 0 {
            let idx = loc_find_sym(rsym)
            if idx >= 0 {
                let fl: i64 = g_loc_flags[idx]
                if ((fl & LF_PARAM) != 0 && (fl & LF_TAKE_PARAM) == 0) || (fl & LF_REF) != 0 || (fl & LF_BORROWED) != 0 {
                    diag_error(
                        "cannot_move_borrowed",
                        str.concat("cannot move field out of borrowed value `", str.concat(sym_str(rsym), "`")),
                        st, en,
                        "accept ownership with `take` or clone the field explicitly"
                    )
                }
            }
        }
    }
}

fn chk_origin_label(orig: i64) -> str {
    if orig == PROV_TEMP { return "<temporary>" }
    if orig == PROV_STATIC_OWN { return "static" }
    if orig == PROV_ESCAPED_LOC {
        if str.len(g_chk_last_escaped_name) > 0 { return g_chk_last_escaped_name }
        return "<local>"
    }
    if orig == PROV_STATIC_REF { return "static" }
    if orig > 0 && orig <= PROV_SLOT_MAX {
        let slot = orig - 1
        if slot >= 0 && slot < g_loc_sym.len() { return sym_str(g_loc_sym[slot]) }
    }
    "<local>"
}

fn chk_check_single_ret_origin(orig: i64, rv: i64, st: i64, en: i64) -> bool {
    if orig <= 0 { return true }
    if orig == PROV_STATIC_REF {
        if g_cur_fn_ret_is_ref != 0 && g_cur_fn_ret_has_prov != 0 && g_cur_fn_ret_prov != 0 && g_cur_fn_ret_allows_static == 0 {
            // Static literals outlive every scope; allow returning static into any `ref` return
            return true
        }
        return true
    }
    if orig == PROV_STATIC_OWN {
        if g_cur_fn_ret_is_ref != 0 || g_cur_fn_ret_allows_static != 0 { return true }
        diag_error(
            "borrowed_value_escape",
            "cannot return `static` owned value by value",
            st, en,
            "return a borrow (`-> ref T of(static)`) or clone the value explicitly"
        )
        return false
    }
    if orig == PROV_TEMP {
        if g_cur_fn_ret_is_ref != 0 || g_cur_fn_ret_has_prov != 0 {
            diag_error(
                "dangling_ref_escape",
                "cannot return reference borrowing a temporary value",
                st, en,
                "return an owned value or borrow from a function parameter"
            )
            return false
        }
        return true
    }
    if orig == PROV_ESCAPED_LOC {
        diag_error(
            "dangling_ref_escape",
            str.concat("cannot return value borrowing local `", str.concat(chk_origin_label(orig), "`")),
            st, en,
            "return an owned value or borrow from a function parameter"
        )
        return false
    }
    if orig <= PROV_SLOT_MAX {
        let slot = orig - 1
        if slot < 0 || slot >= g_loc_flags.len() {
            diag_error("dangling_ref_escape", "cannot return value borrowing a local variable", st, en, "return an owned value instead")
            return false
        }
        let fl: i64 = g_loc_flags[slot]
        let nm = sym_str(g_loc_sym[slot])
        let is_borrow_param = (fl & LF_PARAM) != 0 && (fl & LF_TAKE_PARAM) == 0
        if !is_borrow_param {
            diag_error(
                "dangling_ref_escape",
                str.concat("cannot return reference or borrowed value pointing to local `", str.concat(nm, "`")),
                st, en,
                "return an owned value (or transfer ownership with `take`) instead"
            )
            return false
        }
        // Origin is a borrowing parameter (`PM_READ` / `PM_MUT` / `ref`)
        if prov_has(g_cur_fn_ret_prov, orig) { return true }
        if g_cur_fn_ret_is_ref != 0 || g_cur_fn_ret_has_prov != 0 {
            diag_error(
                "provenance_mismatch",
                str.concat("cannot return borrow of parameter `", str.concat(nm, "` not listed in return provenance `of(...)`")),
                st, en,
                str.concat("add `", str.concat(nm, "` to the return type's `of(...)` clause"))
            )
            return false
        }
        diag_error(
            "borrowed_value_escape",
            str.concat("cannot return borrowed parameter `", str.concat(nm, "` as an owned value")),
            st, en,
            str.concat("take ownership with `take ", str.concat(nm, str.concat("`, return a borrow with `ref ... of(", str.concat(nm, ")`, or construct/clone a fresh value"))))
        )
        return false
    }
    true
}

fn check_return_ownership_and_escape(rv: i64, rty: i64, rtn: i64, rtnode: i64, rtup: i64, rprov: i64, rarena: i64, ris_mut: i64, st: i64, en: i64) {
    if rv < 0 { return }
    if g_cur_fn_is_generic_tmpl != 0 { return }
    // 1. Arena escape check: returning an arena-allocated value from inside `with Arena.new()`
    if g_cur_arena_depth > 0 {
        if rarena > 0 || chk_is_arena_alloc_type(rty, rtn, rtnode, rtup) || chk_is_arena_alloc_type(g_cur_fn_ret_ty, 0, g_cur_fn_ret_tnode, g_cur_fn_ret_tup) {
            if !chk_is_droppable_type(rty, rtn, rtnode) && !chk_is_droppable_type(g_cur_fn_ret_ty, 0, g_cur_fn_ret_tnode) {
                diag_error(
                    "arena_escape",
                    "cannot return arena-allocated value out of `with Arena.new()` scope",
                    st, en,
                    "return a scalar/heap-owned value or allocate outside `with Arena.new()`"
                )
                return
            }
        }
    }
    // 2. If returning `ref T` / `ref mut T`: compute full borrow origin of `rv`
    if expr_always_exits(rv) { return }
    var check_p = rprov
    if g_cur_fn_ret_is_ref != 0 {
        if check_p == 0 { check_p = chk_arg_borrow_origin(rv, rprov) }
        if g_cur_fn_ret_is_mut_ref != 0 && ris_mut == 0 {
            let rs = root_place_sym(rv)
            let ridx = if rs > 0 { loc_find_sym(rs) } else { -1 }
            if ridx >= 0 && (g_loc_flags[ridx] & LF_MUT) == 0 {
                diag_error(
                    "cannot_mutate_ref",
                    str.concat("cannot return immutable binding `", str.concat(sym_str(rs), "` as `ref mut`")),
                    st, en,
                    "declare the source `mut` or return an immutable `ref`"
                )
            }
        }
    } else if g_cur_fn_ret_has_prov == 0 && !chk_is_noncopy_type(rty, rtn, rtnode, rtup) &&
        !chk_is_noncopy_type(g_cur_fn_ret_ty, 0, g_cur_fn_ret_tnode, g_cur_fn_ret_tup) && rty != TY_FN
    {
        // Returning a pure Copy primitive (`i64`, `f64`, `bool`, unit enum, `copy struct`) by value
        return
    }
    if check_p == 0 { return }
    if check_p > 0 {
        let _ = chk_check_single_ret_origin(check_p, rv, st, en)
        return
    }
    let parts = str.split(g_chk_str_pool.get(0 - check_p - 1), ",")
    var i: i64 = 0
    while i < parts.len() {
        let v = str.parse_i64_or(parts.get(i), 0)
        if v > 0 && !chk_check_single_ret_origin(v, rv, st, en) { return }
        i += 1
    }
}

fn chk_prov_has_local_at_or_above(pset: i64, min_blk_depth: i64) -> i64 {
    if pset == 0 { return 0 }
    if pset > 0 {
        if pset == PROV_TEMP || pset == PROV_ESCAPED_LOC { return pset }
        if pset <= PROV_SLOT_MAX {
            let slot = pset - 1
            if slot >= 0 && slot < g_loc_blk_depth.len() && g_loc_blk_depth[slot] >= min_blk_depth && (g_loc_flags[slot] & LF_PARAM) == 0 {
                return pset
            }
        }
        return 0
    }
    let parts = str.split(g_chk_str_pool.get(0 - pset - 1), ",")
    var i: i64 = 0
    while i < parts.len() {
        let v = str.parse_i64_or(parts.get(i), 0)
        if v > 0 {
            let hit = chk_prov_has_local_at_or_above(v, min_blk_depth)
            if hit > 0 { return hit }
        }
        i += 1
    }
    0
}

fn chk_prov_has_non_self_origin(pset: i64, allowed_slot: i64) -> i64 {
    if pset == 0 { return 0 }
    if pset > 0 {
        if pset == PROV_STATIC_REF { return 0 }
        if allowed_slot >= 0 && pset == allowed_slot + 1 { return 0 }
        return pset
    }
    let parts = str.split(g_chk_str_pool.get(0 - pset - 1), ",")
    var i: i64 = 0
    while i < parts.len() {
        let v = str.parse_i64_or(parts.get(i), 0)
        if v > 0 {
            let hit = chk_prov_has_non_self_origin(v, allowed_slot)
            if hit > 0 { return hit }
        }
        i += 1
    }
    0
}

fn chk_scan_closure_free_prov(node: i64, param_mark: i64) -> i64 {
    if node < 0 { return 0 }
    let k: i64 = g_n_kind[node]
    if k == NK_PATH {
        let idx = loc_find_sym(g_n_sym0[node])
        if idx >= 0 && idx < param_mark {
            let fl: i64 = g_loc_flags[idx]
            if (fl & LF_REF) != 0 {
                if g_loc_prov[idx] != 0 { return g_loc_prov[idx] }
                return idx + 1
            }
            if chk_is_noncopy_type(g_loc_ty[idx], g_loc_tname[idx], g_loc_tnode[idx], g_loc_tup[idx]) {
                if g_loc_prov[idx] != 0 { return g_loc_prov[idx] }
                if (fl & LF_PARAM) != 0 && (fl & LF_TAKE_PARAM) == 0 { return idx + 1 }
                if (fl & LF_OWNED_VAL) != 0 || (fl & LF_TAKE_PARAM) != 0 { return idx + 1 }
            }
        }
        return 0
    }
    if k == NK_LIT_INT || k == NK_LIT_FLOAT || k == NK_LIT_BOOL || k == NK_LIT_CHAR ||
        k == NK_LIT_BYTE || k == NK_LIT_STR || k == NK_LIT_CSTR || k == NK_LIT_BSTR ||
        k == NK_LIT_TAGSTR || k == NK_CONTINUE
    {
        return 0
    }
    var res: i64 = 0
    if k == NK_BLOCK {
        var i: i64 = 0
        while i < ast_clen(node) {
            res = prov_union(res, chk_scan_closure_free_prov(ast_child(node, i), param_mark))
            i += 1
        }
        return prov_union(res, chk_scan_closure_free_prov(g_n_i0[node], param_mark))
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR { return chk_scan_closure_free_prov(g_n_i1[node], param_mark) }
    if k == NK_STMT_EXPR || k == NK_STMT_DEFER || k == NK_RETURN || k == NK_THROW ||
        k == NK_BECOME || k == NK_BREAK || k == NK_TRY || k == NK_COMPTIME ||
        k == NK_LOOP || k == NK_FIELD_ACCESS || k == NK_CAST || k == NK_IS
    {
        return chk_scan_closure_free_prov(g_n_i0[node], param_mark)
    }
    if k == NK_UNARY { return chk_scan_closure_free_prov(g_n_i1[node], param_mark) }
    if k == NK_BINARY || k == NK_ASSIGN {
        return prov_union(chk_scan_closure_free_prov(g_n_i1[node], param_mark), chk_scan_closure_free_prov(g_n_i2[node], param_mark))
    }
    if k == NK_INDEX || k == NK_WHILE || k == NK_FOR || k == NK_RANGE || k == NK_CATCH ||
        k == NK_STMT_CHECK || k == NK_STMT_ASSERT
    {
        return prov_union(chk_scan_closure_free_prov(g_n_i0[node], param_mark), chk_scan_closure_free_prov(g_n_i1[node], param_mark))
    }
    if k == NK_IF {
        res = chk_scan_closure_free_prov(g_n_i0[node], param_mark)
        res = prov_union(res, chk_scan_closure_free_prov(g_n_i1[node], param_mark))
        return prov_union(res, chk_scan_closure_free_prov(g_n_i2[node], param_mark))
    }
    if k == NK_CALL || k == NK_METHOD_CALL {
        res = chk_scan_closure_free_prov(g_n_i0[node], param_mark)
        var i: i64 = 0
        while i < ast_clen(node) {
            res = prov_union(res, chk_scan_closure_free_prov(g_n_i0[ast_child(node, i)], param_mark))
            i += 1
        }
        return res
    }
    if k == NK_MATCH {
        res = chk_scan_closure_free_prov(g_n_i0[node], param_mark)
        var i: i64 = 0
        while i < ast_clen(node) {
            let arm = ast_child(node, i)
            res = prov_union(res, chk_scan_closure_free_prov(g_n_i1[arm], param_mark))
            res = prov_union(res, chk_scan_closure_free_prov(g_n_i2[arm], param_mark))
            i += 1
        }
        return res
    }
    if k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE || k == NK_INTERP_STR {
        var i: i64 = 0
        while i < ast_clen(node) {
            let ch = ast_child(node, i)
            let ev = if g_n_kind[ch] == NK_ARG { g_n_i0[ch] } else { ch }
            res = prov_union(res, chk_scan_closure_free_prov(ev, param_mark))
            i += 1
        }
        return res
    }
    if k == NK_CLOSURE { return chk_scan_closure_free_prov(g_n_i0[node], param_mark) }
    0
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

@inline
fn dbm_is_int_loc(idx: i64) -> bool {
    idx >= 0 && (g_loc_ty[idx] == TY_INT || g_loc_ty[idx] == TY_ANY)
}

fn dbm_cond_upper_bounds_sym(cond: i64, sym: i64) -> bool {
    if cond < 0 || sym <= 0 { return false }
    let k: i64 = g_n_kind[cond]
    if k == NK_METHOD_CALL && ast_clen(cond) == 1 {
        let ms: i64 = g_n_sym0[cond]
        if ms == SYM_LIKELY || ms == SYM_UNLIKELY {
            return dbm_cond_upper_bounds_sym(g_n_i0[ast_child(cond, 0)], sym)
        }
    }
    if k == NK_CALL && ast_clen(cond) == 1 {
        let cal: i64 = g_n_i0[cond]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let cs: i64 = g_n_sym0[cal]
            if cs == SYM_LIKELY || cs == SYM_UNLIKELY {
                return dbm_cond_upper_bounds_sym(g_n_i0[ast_child(cond, 0)], sym)
            }
        }
    }
    if k != NK_BINARY { return false }
    let op: i64 = g_n_i0[cond]
    let lhs: i64 = g_n_i1[cond]
    let rhs: i64 = g_n_i2[cond]
    if op == BOP_AND {
        return dbm_cond_upper_bounds_sym(lhs, sym) || dbm_cond_upper_bounds_sym(rhs, sym)
    }
    if lhs < 0 || rhs < 0 { return false }
    var target: i64 = -1
    var bound: i64 = -1
    if op == BOP_LT || op == BOP_LE {
        target = lhs
        bound = rhs
    } else if op == BOP_GT || op == BOP_GE {
        target = rhs
        bound = lhs
    } else {
        return false
    }
    var matches = false
    let tk: i64 = g_n_kind[target]
    if tk == NK_PATH && g_n_sym0[target] == sym {
        matches = true
    } else if tk == NK_BINARY && g_n_i0[target] == BOP_ADD {
        let bl: i64 = g_n_i1[target]
        let br: i64 = g_n_i2[target]
        if bl >= 0 && br >= 0 && g_n_kind[bl] == NK_PATH && g_n_sym0[bl] == sym &&
           g_n_kind[br] == NK_LIT_INT && g_n_i0[br] >= 0 && g_n_i0[br] <= SAFE_STEP_MAX
        {
            matches = true
        }
    }
    if !matches { return false }
    if expr_len_of_vec(bound) != 0 { return true }
    let bk: i64 = g_n_kind[bound]
    if bk == NK_LIT_INT && g_n_i0[bound] >= 0 && g_n_i0[bound] <= SAFE_IDX_MAX { return true }
    if bk == NK_PATH {
        let ridx = loc_find_sym(g_n_sym0[bound])
        if ridx >= 0 && (g_loc_flags[ridx] & LF_MUT) == 0 &&
           ((g_loc_flags[ridx] & LF_SAFE_IDX) != 0 || g_loc_len_of[ridx] != 0)
        {
            return true
        }
    }
    false
}

fn dbm_prescan_loop_mutations_ctx(node: i64, limit: i64, loop_cond: i64) {
    if node < 0 { return }
    let k: i64 = g_n_kind[node]
    if k == NK_ASSIGN {
        let target: i64 = g_n_i1[node]
        let aop: i64 = g_n_i0[node]
        let val: i64 = g_n_i2[node]
        let rsym = root_place_sym(target)
        let idx = loc_find_sym(rsym)
        if idx >= 0 && idx < limit {
            let is_small_step = val >= 0 && g_n_kind[val] == NK_LIT_INT &&
                g_n_i0[val] >= 0 && g_n_i0[val] <= SAFE_STEP_MAX
            if aop == AOP_ADD && g_n_kind[target] == NK_PATH && is_small_step &&
               g_loc_ity[idx] == ITY_NONE && (g_loc_flags[idx] & LF_SAFE_IDX) != 0 &&
               loop_cond >= 0 && dbm_cond_upper_bounds_sym(loop_cond, g_loc_sym[idx])
            {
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
        dbm_prescan_loop_mutations_ctx(val, limit, loop_cond)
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
        dbm_prescan_loop_mutations_ctx(recv, limit, loop_cond)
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
            dbm_prescan_loop_mutations_ctx(av, limit, loop_cond)
            i += 1
        }
        return
    }
    if k == NK_CALL {
        var fn_node: i64 = -1
        let cal: i64 = g_n_i0[node]
        dbm_prescan_loop_mutations_ctx(cal, limit, loop_cond)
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
            dbm_prescan_loop_mutations_ctx(av, limit, loop_cond)
            i += 1
        }
        return
    }
    if k == NK_BLOCK {
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n { dbm_prescan_loop_mutations_ctx(ast_child(node, i), limit, loop_cond); i += 1 }
        dbm_prescan_loop_mutations_ctx(g_n_i0[node], limit, loop_cond)
        return
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR { dbm_prescan_loop_mutations_ctx(g_n_i1[node], limit, loop_cond); return }
    if k == NK_WITH || k == NK_HANDLE {
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n { dbm_prescan_loop_mutations_ctx(ast_child(node, i), limit, loop_cond); i += 1 }
        dbm_prescan_loop_mutations_ctx(g_n_i0[node], limit, loop_cond)
        return
    }
    if k == NK_LOOP {
        dbm_prescan_loop_mutations_ctx(g_n_i0[node], limit, -1)
        return
    }
    if k == NK_CLOSURE {
        dbm_prescan_loop_mutations_ctx(g_n_i0[node], limit, -1)
        return
    }
    if k == NK_STMT_EXPR || k == NK_STMT_DEFER || k == NK_RETURN || k == NK_THROW ||
       k == NK_BECOME || k == NK_BREAK || k == NK_TRY
    {
        dbm_prescan_loop_mutations_ctx(g_n_i0[node], limit, loop_cond)
        return
    }
    if k == NK_WHILE {
        dbm_prescan_loop_mutations_ctx(g_n_i0[node], limit, -1)
        dbm_prescan_loop_mutations_ctx(g_n_i1[node], limit, g_n_i0[node])
        return
    }
    if k == NK_FOR {
        dbm_prescan_loop_mutations_ctx(g_n_i0[node], limit, loop_cond)
        dbm_prescan_loop_mutations_ctx(g_n_i1[node], limit, -1)
        return
    }
    if k == NK_CATCH || k == NK_STMT_CHECK || k == NK_STMT_ASSERT {
        dbm_prescan_loop_mutations_ctx(g_n_i0[node], limit, loop_cond)
        dbm_prescan_loop_mutations_ctx(g_n_i1[node], limit, loop_cond)
        return
    }
    if k == NK_IF {
        dbm_prescan_loop_mutations_ctx(g_n_i0[node], limit, loop_cond)
        dbm_prescan_loop_mutations_ctx(g_n_i1[node], limit, loop_cond)
        dbm_prescan_loop_mutations_ctx(g_n_i2[node], limit, loop_cond)
        return
    }
    if k == NK_MATCH {
        dbm_prescan_loop_mutations_ctx(g_n_i0[node], limit, loop_cond)
        let n = ast_clen(node)
        var i: i64 = 0
        while i < n {
            let arm = ast_child(node, i)
            dbm_prescan_loop_mutations_ctx(g_n_i1[arm], limit, loop_cond)
            dbm_prescan_loop_mutations_ctx(g_n_i2[arm], limit, loop_cond)
            i += 1
        }
        return
    }
    if k == NK_BINARY {
        dbm_prescan_loop_mutations_ctx(g_n_i1[node], limit, loop_cond)
        dbm_prescan_loop_mutations_ctx(g_n_i2[node], limit, loop_cond)
        return
    }
    if k == NK_UNARY { dbm_prescan_loop_mutations_ctx(g_n_i1[node], limit, loop_cond); return }
    if k == NK_INDEX || k == NK_RANGE {
        dbm_prescan_loop_mutations_ctx(g_n_i0[node], limit, loop_cond)
        dbm_prescan_loop_mutations_ctx(g_n_i1[node], limit, loop_cond)
        return
    }
    if k == NK_FIELD_ACCESS || k == NK_CAST || k == NK_IS {
        dbm_prescan_loop_mutations_ctx(g_n_i0[node], limit, loop_cond)
        return
    }
    if k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE || k == NK_INTERP_STR {
        var i: i64 = 0
        while i < ast_clen(node) {
            let ch = ast_child(node, i)
            dbm_prescan_loop_mutations_ctx(if g_n_kind[ch] == NK_ARG { g_n_i0[ch] } else { ch }, limit, loop_cond)
            i += 1
        }
    }
}

@inline
fn dbm_prescan_loop_mutations(node: i64, limit: i64) {
    dbm_prescan_loop_mutations_ctx(node, limit, -1)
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
        if !chk_is_builtin_len_call(e) { return 0 }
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

@inline
fn dbm_loc_for_path(e: i64) -> i64 {
    var s: i64 = g_n_sym0[e]
    if g_dbm_subst_from > 0 && s == g_dbm_subst_from { s = g_dbm_subst_to }
    loc_find_sym(s)
}

fn apply_dbm_guard_subst(cond: i64, from_sym: i64, to_sym: i64) {
    if cond < 0 || from_sym <= 0 || to_sym <= 0 { return }
    let sf = g_dbm_subst_from
    let st = g_dbm_subst_to
    g_dbm_subst_from = from_sym
    g_dbm_subst_to = to_sym
    apply_dbm_guard(cond)
    g_dbm_subst_from = sf
    g_dbm_subst_to = st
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
        dbm_prescan_loop_mutations(rhs, g_loc_sym.len())
        apply_dbm_guard(rhs)
        return
    }
    if lhs < 0 || rhs < 0 { return }

    let lk: i64 = g_n_kind[lhs]
    let rk: i64 = g_n_kind[rhs]

    if (op == BOP_LT || op == BOP_LE) && lk == NK_PATH {
        let lidx = dbm_loc_for_path(lhs)
        if dbm_is_int_loc(lidx) && g_loc_ity[lidx] != ITY_U64 {
            let vid = expr_len_of_vec(rhs)
            if vid != 0 {
                if op == BOP_LT { dbm_record_lt_len_id(lidx, vid, 1) }
                else { dbm_add_len_of_id(lidx, vid) }
                if g_loc_ity[lidx] == ITY_NONE && (g_loc_flags[lidx] & LF_NONNEG) != 0 {
                    g_loc_flags[lidx] = g_loc_flags[lidx] | LF_SAFE_IDX
                }
            } else if rk == NK_LIT_INT && g_n_i0[rhs] >= 0 && g_n_i0[rhs] <= SAFE_IDX_MAX &&
                      g_loc_ity[lidx] == ITY_NONE && (g_loc_flags[lidx] & LF_NONNEG) != 0
            {
                g_loc_flags[lidx] = g_loc_flags[lidx] | LF_SAFE_IDX
            }
        }
    }
    if (op == BOP_LE || op == BOP_LT) && lk == NK_BINARY && g_n_i0[lhs] == BOP_ADD {
        let bl: i64 = g_n_i1[lhs]
        let br: i64 = g_n_i2[lhs]
        if bl >= 0 && br >= 0 && g_n_kind[bl] == NK_PATH && g_n_kind[br] == NK_LIT_INT &&
           g_n_i0[br] >= 0 && g_n_i0[br] <= SAFE_STEP_MAX
        {
            var span_w: i64 = g_n_i0[br]
            if op == BOP_LT { span_w += 1 }
            if span_w >= 1 {
                let lidx = dbm_loc_for_path(bl)
                // Require `bl` to be an i64 already proven in [0, SAFE_IDX_MAX] so `bl + br` cannot overflow!
                if dbm_is_int_loc(lidx) && g_loc_ity[lidx] == ITY_NONE && (g_loc_flags[lidx] & LF_SAFE_IDX) != 0 {
                    let vid = expr_len_of_vec(rhs)
                    if vid != 0 { dbm_record_lt_len_id(lidx, vid, span_w) }
                }
            }
        }
    }
    if op == BOP_GE && lk == NK_PATH && rk == NK_LIT_INT {
        let lidx = dbm_loc_for_path(lhs)
        if dbm_is_int_loc(lidx) {
            let lity: i64 = g_loc_ity[lidx]
            let c: i64 = g_n_i0[rhs]
            if lity == ITY_U64 {
                if c != 0 { g_loc_flags[lidx] = g_loc_flags[lidx] | LF_NONZERO }
            } else if c >= 0 {
                var fl: i64 = g_loc_flags[lidx] | LF_NONNEG
                if c > 0 { fl = fl | LF_POS | LF_NONZERO }
                if lity == ITY_NONE && (g_loc_lt_len[lidx] != 0 || g_loc_len_of[lidx] != 0) { fl = fl | LF_SAFE_IDX }
                g_loc_flags[lidx] = fl
            }
        }
    }
    if op == BOP_GT && lk == NK_PATH && rk == NK_LIT_INT {
        let lidx = dbm_loc_for_path(lhs)
        if dbm_is_int_loc(lidx) {
            let lity: i64 = g_loc_ity[lidx]
            let c: i64 = g_n_i0[rhs]
            if lity == ITY_U64 {
                g_loc_flags[lidx] = g_loc_flags[lidx] | LF_NONZERO
            } else if c >= 0 {
                var fl: i64 = g_loc_flags[lidx] | LF_NONNEG | LF_POS | LF_NONZERO
                if lity == ITY_NONE && (g_loc_lt_len[lidx] != 0 || g_loc_len_of[lidx] != 0) { fl = fl | LF_SAFE_IDX }
                g_loc_flags[lidx] = fl
            }
        }
    }
    if op == BOP_NE && lk == NK_PATH && rk == NK_LIT_INT && g_n_i0[rhs] == 0 {
        let lidx = dbm_loc_for_path(lhs)
        if dbm_is_int_loc(lidx) { g_loc_flags[lidx] = g_loc_flags[lidx] | LF_NONZERO }
    }
    if op == BOP_NE && lk == NK_LIT_INT && g_n_i0[lhs] == 0 && rk == NK_PATH {
        let ridx = dbm_loc_for_path(rhs)
        if dbm_is_int_loc(ridx) { g_loc_flags[ridx] = g_loc_flags[ridx] | LF_NONZERO }
    }
    if (op == BOP_LE || op == BOP_LT) && lk == NK_LIT_INT && rk == NK_PATH {
        let ridx = dbm_loc_for_path(rhs)
        if dbm_is_int_loc(ridx) {
            let rity: i64 = g_loc_ity[ridx]
            let c: i64 = g_n_i0[lhs]
            if rity == ITY_U64 {
                if op == BOP_LT || c != 0 { g_loc_flags[ridx] = g_loc_flags[ridx] | LF_NONZERO }
            } else if c >= 0 {
                var fl: i64 = g_loc_flags[ridx] | LF_NONNEG
                if op == BOP_LT || c > 0 { fl = fl | LF_POS | LF_NONZERO }
                if rity == ITY_NONE && (g_loc_lt_len[ridx] != 0 || g_loc_len_of[ridx] != 0) { fl = fl | LF_SAFE_IDX }
                g_loc_flags[ridx] = fl
            }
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
        dbm_prescan_loop_mutations(rhs, g_loc_sym.len())
        apply_dbm_neg_guard(rhs)
        return
    }
    if lhs < 0 || rhs < 0 { return }
    let lk: i64 = g_n_kind[lhs]
    let rk: i64 = g_n_kind[rhs]
    if (op == BOP_GE || op == BOP_GT) && lk == NK_PATH {
        let lidx = dbm_loc_for_path(lhs)
        if dbm_is_int_loc(lidx) && g_loc_ity[lidx] != ITY_U64 {
            let vid = expr_len_of_vec(rhs)
            if vid != 0 {
                if op == BOP_GE { dbm_record_lt_len_id(lidx, vid, 1) }
                else { dbm_add_len_of_id(lidx, vid) }
                if g_loc_ity[lidx] == ITY_NONE && (g_loc_flags[lidx] & LF_NONNEG) != 0 {
                    g_loc_flags[lidx] = g_loc_flags[lidx] | LF_SAFE_IDX
                }
            } else if rk == NK_LIT_INT && g_n_i0[rhs] >= 0 && g_n_i0[rhs] <= SAFE_IDX_MAX &&
                      g_loc_ity[lidx] == ITY_NONE && (g_loc_flags[lidx] & LF_NONNEG) != 0
            {
                g_loc_flags[lidx] = g_loc_flags[lidx] | LF_SAFE_IDX
            }
        }
    }
    if (op == BOP_GT || op == BOP_GE) && lk == NK_BINARY && g_n_i0[lhs] == BOP_ADD {
        let bl: i64 = g_n_i1[lhs]
        let br: i64 = g_n_i2[lhs]
        if bl >= 0 && br >= 0 && g_n_kind[bl] == NK_PATH && g_n_kind[br] == NK_LIT_INT &&
           g_n_i0[br] >= 0 && g_n_i0[br] <= SAFE_STEP_MAX
        {
            var span_w: i64 = g_n_i0[br]
            if op == BOP_GE { span_w += 1 }
            if span_w >= 1 {
                let lidx = dbm_loc_for_path(bl)
                if dbm_is_int_loc(lidx) && g_loc_ity[lidx] == ITY_NONE && (g_loc_flags[lidx] & LF_SAFE_IDX) != 0 {
                    let vid = expr_len_of_vec(rhs)
                    if vid != 0 { dbm_record_lt_len_id(lidx, vid, span_w) }
                }
            }
        }
    }
    if (op == BOP_LT || op == BOP_LE) && lk == NK_PATH && rk == NK_LIT_INT {
        let lidx = dbm_loc_for_path(lhs)
        if dbm_is_int_loc(lidx) {
            let lity: i64 = g_loc_ity[lidx]
            let c: i64 = g_n_i0[rhs]
            if lity == ITY_U64 {
                if op == BOP_LE || c != 0 { g_loc_flags[lidx] = g_loc_flags[lidx] | LF_NONZERO }
            } else if c >= 0 {
                var fl: i64 = g_loc_flags[lidx] | LF_NONNEG
                if op == BOP_LE || c > 0 { fl = fl | LF_POS | LF_NONZERO }
                if lity == ITY_NONE && (g_loc_lt_len[lidx] != 0 || g_loc_len_of[lidx] != 0) { fl = fl | LF_SAFE_IDX }
                g_loc_flags[lidx] = fl
            }
        }
    }
    if op == BOP_EQ && lk == NK_PATH && rk == NK_LIT_INT && g_n_i0[rhs] == 0 {
        let lidx = dbm_loc_for_path(lhs)
        if dbm_is_int_loc(lidx) { g_loc_flags[lidx] = g_loc_flags[lidx] | LF_NONZERO }
    }
    if op == BOP_EQ && lk == NK_LIT_INT && g_n_i0[lhs] == 0 && rk == NK_PATH {
        let ridx = dbm_loc_for_path(rhs)
        if dbm_is_int_loc(ridx) { g_loc_flags[ridx] = g_loc_flags[ridx] | LF_NONZERO }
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
    if k == NK_LIT_INT {
        let raw: i64 = g_n_i0[e]
        if raw < 0 { return false }
        let sf: i64 = g_n_sym1[e]
        if sf > 0 {
            let ity = chk_ity_from_sym(sf)
            if ity != ITY_NONE && ity != ITY_U64 { return chk_ity_narrow(raw, ity) >= 0 }
        }
        return true
    }
    if k == NK_PATH {
        let idx = loc_find_sym(g_n_sym0[e])
        if idx >= 0 { return (g_loc_flags[idx] & LF_NONNEG) != 0 }
        return false
    }
    if k == NK_METHOD_CALL && g_n_sym0[e] == SYM_LEN { return chk_is_builtin_len_call(e) }
    false
}

fn is_expr_nonzero(e: i64) -> bool {
    if e < 0 { return false }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT {
        let raw: i64 = g_n_i0[e]
        let sf: i64 = g_n_sym1[e]
        if sf > 0 {
            let ity = chk_ity_from_sym(sf)
            if ity != ITY_NONE && ity != ITY_U64 { return chk_ity_narrow(raw, ity) != 0 }
        }
        return raw != 0
    }
    if k == NK_UNARY && g_n_i0[e] == UOP_NEG {
        let inner: i64 = g_n_i1[e]
        if inner >= 0 && g_n_kind[inner] == NK_LIT_INT {
            let raw: i64 = g_n_i0[inner]
            let sf: i64 = g_n_sym1[inner]
            if sf > 0 {
                let ity = chk_ity_from_sym(sf)
                if ity != ITY_NONE && ity != ITY_U64 { return chk_ity_narrow(0 - raw, ity) != 0 }
            }
            return raw != 0
        }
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
        if idx >= 0 && g_loc_ity[idx] != ITY_U64 {
            if (g_loc_flags[idx] & LF_NONNEG) != 0 && g_loc_headroom[idx] >= width && dbm_id_has(g_loc_lt_len[idx], vsym) {
                g_proved_bounds.insert(ast_span_key(id))
            }
        }
        return
    }
    if ik == NK_BINARY && g_n_i0[index] == BOP_ADD {
        let il: i64 = g_n_i1[index]
        let ir: i64 = g_n_i2[index]
        if il >= 0 && ir >= 0 && g_n_kind[il] == NK_PATH && g_n_kind[ir] == NK_LIT_INT &&
           g_n_i0[ir] >= 0 && g_n_i0[ir] <= SAFE_STEP_MAX
        {
            if g_n_i0[ir] > 0x7FFFFFFFFFFFFFFF - width { return }
            let need: i64 = g_n_i0[ir] + width
            let idx = loc_find_sym(g_n_sym0[il])
            if idx >= 0 && g_loc_ity[idx] == ITY_NONE {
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
// Static Precondition (`requires`), Refinement & Postcondition Verifier
// ---------------------------------------------------------------------------
fn chk_find_param_arg(psym: i64, fn_node: i64, call_e: i64, recv: i64) -> i64 {
    g_chk_param_ity = ITY_NONE
    if fn_node < 0 || psym <= 0 { return -1 }
    let fcl = ast_clen(fn_node)
    let nargs = if call_e >= 0 { ast_clen(call_e) } else { 0 }
    var p_idx: i64 = 0
    var has_self = false
    var i: i64 = 0
    while i < fcl {
        let ch = ast_child(fn_node, i)
        if g_n_kind[ch] == NK_PARAM {
            if p_idx == 0 && g_n_i2[ch] != 0 && recv >= 0 {
                has_self = true
                if g_n_sym0[ch] == psym {
                    g_chk_param_ity = chk_ity_from_type_node(g_n_i1[ch])
                    return recv
                }
            } else if g_n_sym0[ch] == psym {
                g_chk_param_ity = chk_ity_from_type_node(g_n_i1[ch])
                if call_e < 0 { return -1 }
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

fn chk_find_param_ity(psym: i64, fn_node: i64) -> i64 {
    if fn_node < 0 || psym <= 0 { return -1 }
    let fcl = ast_clen(fn_node)
    var i: i64 = 0
    while i < fcl {
        let ch = ast_child(fn_node, i)
        if g_n_kind[ch] == NK_PARAM && g_n_sym0[ch] == psym {
            return chk_ity_from_type_node(g_n_i1[ch])
        }
        i += 1
    }
    -1
}

fn chk_subst_req_expr(e: i64, fn_node: i64, call_e: i64, recv: i64) -> i64 {
    if e >= 0 && g_n_kind[e] == NK_PATH {
        if fn_node >= 0 {
            let arg = chk_find_param_arg(g_n_sym0[e], fn_node, call_e, recv)
            if arg >= 0 { return arg }
        } else if g_chk_bind_sym > 0 && g_n_sym0[e] == g_chk_bind_sym && g_chk_bind_expr >= 0 {
            return g_chk_bind_expr
        }
    }
    e
}

// Combines operand integer types matching `mir_lower.grace:ml_bin_combine_ftag`.
// Returns `-1` on mixed `u64` vs non-literal signed operands so the prover stays conservative (`REQ_UNKNOWN`).
fn chk_combine_req_ity(op: i64, le: i64, lity: i64, luntyped: i64, re: i64, rity: i64, runtyped: i64) -> i64 {
    if op == BOP_SHL || op == BOP_SHR { return lity }
    if lity == rity { return lity }
    if lity != ITY_NONE && runtyped != 0 {
        if lity != ITY_U64 && chk_ity_is_unsigned(lity) && re >= 0 && g_n_kind[re] == NK_LIT_INT && g_n_i0[re] < 0 {
            return -1
        }
        return lity
    }
    if rity != ITY_NONE && luntyped != 0 {
        if rity != ITY_U64 && chk_ity_is_unsigned(rity) && le >= 0 && g_n_kind[le] == NK_LIT_INT && g_n_i0[le] < 0 {
            return -1
        }
        return rity
    }
    if chk_ity_is_unsigned(lity) && chk_ity_is_unsigned(rity) { return ITY_U64 }
    if lity == ITY_U64 || rity == ITY_U64 { return -1 }
    ITY_NONE
}

fn chk_infer_req_ity(e: i64, fn_node: i64, depth: i64) -> i64 {
    if e < 0 || depth > 16 { return ITY_NONE }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT {
        let sf: i64 = g_n_sym1[e]
        return if sf > 0 { chk_ity_from_sym(sf) } else { ITY_NONE }
    }
    if k == NK_CAST {
        return chk_ity_from_type_node(g_n_i1[e])
    }
    if k == NK_PATH {
        let sym: i64 = g_n_sym0[e]
        if fn_node >= 0 {
            let pity = chk_find_param_ity(sym, fn_node)
            if pity >= 0 { return pity }
            let saved_mod = g_cur_mod
            g_cur_mod = g_n_mod[fn_node]
            let nid = mod_resolve_local_sym(g_cur_mod, sym)
            let rmod = g_res_mod
            g_cur_mod = saved_mod
            if nid >= 0 && (g_n_kind[nid] == NK_CONST || g_n_kind[nid] == NK_STATIC) {
                let s2 = g_cur_mod
                g_cur_mod = rmod
                let city = chk_ity_from_type_node(g_n_i0[nid])
                g_cur_mod = s2
                return city
            }
            return ITY_NONE
        }
        if g_chk_bind_sym > 0 && sym == g_chk_bind_sym { return g_chk_bind_ity }
        let idx = loc_find_sym(sym)
        if idx >= 0 { return g_loc_ity[idx] }
        let nid = mod_resolve_local_sym(g_cur_mod, sym)
        if nid >= 0 && (g_n_kind[nid] == NK_CONST || g_n_kind[nid] == NK_STATIC) {
            let gk = (g_res_mod << 32) | (g_res_sym & 0xFFFFFFFF)
            return g_global_ity.get_or(gk, ITY_NONE)
        }
        return ITY_NONE
    }
    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        if op == UOP_NEG || op == UOP_BITNOT || op == UOP_MUT || op == UOP_TAKE {
            return chk_infer_req_ity(g_n_i1[e], fn_node, depth + 1)
        }
        return ITY_NONE
    }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        if op >= BOP_EQ && op <= BOP_OR { return ITY_NONE }
        let le: i64 = g_n_i1[e]
        let re: i64 = g_n_i2[e]
        let lity = chk_infer_req_ity(le, fn_node, depth + 1)
        let rity = chk_infer_req_ity(re, fn_node, depth + 1)
        let lu: i64 = if le >= 0 && g_n_kind[le] == NK_LIT_INT && g_n_sym1[le] == 0 { 1 } else { 0 }
        let ru: i64 = if re >= 0 && g_n_kind[re] == NK_LIT_INT && g_n_sym1[re] == 0 { 1 } else { 0 }
        let c = chk_combine_req_ity(op, le, lity, lu, re, rity, ru)
        return if c >= 0 { c } else { ITY_NONE }
    }
    if k == NK_COMPTIME {
        let inner: i64 = g_n_i0[e]
        if inner >= 0 && g_n_kind[inner] == NK_BLOCK && ast_clen(inner) == 0 {
            return chk_infer_req_ity(g_n_i0[inner], fn_node, depth + 1)
        }
        return chk_infer_req_ity(inner, fn_node, depth + 1)
    }
    if k == NK_CALL && fn_node < 0 {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH && loc_find_sym(g_n_sym0[cal]) < 0 {
            let nid = mod_resolve_local_sym(g_cur_mod, g_n_sym0[cal])
            if nid >= 0 && g_n_kind[nid] == NK_FN {
                let s2 = g_cur_mod
                g_cur_mod = g_res_mod
                let rity = chk_ity_from_type_node(g_n_i1[nid])
                g_cur_mod = s2
                return rity
            }
        }
    }
    ITY_NONE
}

fn chk_eval_req_int(e: i64, fn_node: i64, call_e: i64, recv: i64, depth: i64) -> i64 {
    g_chk_ce_ok = 0
    g_chk_ce_ity = ITY_NONE
    g_chk_ce_untyped = 0
    if e < 0 || depth > 24 { return 0 }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT {
        let sf: i64 = g_n_sym1[e]
        let raw: i64 = g_n_i0[e]
        if sf > 0 {
            let ity = chk_ity_from_sym(sf)
            if ity != ITY_NONE && ity != ITY_U64 {
                if raw < 0 || raw != chk_ity_narrow(raw, ity) { return 0 }
            }
            g_chk_ce_ity = ity
            g_chk_ce_untyped = 0
            g_chk_ce_ok = 1
            return raw
        }
        g_chk_ce_ity = ITY_NONE
        g_chk_ce_untyped = 1
        g_chk_ce_ok = 1
        return raw
    }
    if k == NK_LIT_CHAR || k == NK_LIT_BYTE || k == NK_LIT_BOOL {
        g_chk_ce_ity = ITY_NONE
        g_chk_ce_untyped = 0
        g_chk_ce_ok = 1
        return g_n_i0[e]
    }
    if k == NK_PATH {
        let sym: i64 = g_n_sym0[e]
        if fn_node >= 0 {
            let arg = chk_find_param_arg(sym, fn_node, call_e, recv)
            let pity = g_chk_param_ity
            if arg >= 0 {
                let v = chk_eval_req_int(arg, -1, -1, -1, depth + 1)
                if g_chk_ce_ok == 0 { return 0 }
                if !chk_ity_val_fits(v, g_chk_ce_ity, g_chk_ce_untyped, pity) {
                    g_chk_ce_ok = 0
                    return 0
                }
                g_chk_ce_ity = pity
                g_chk_ce_untyped = 0
                return chk_ity_narrow(v, pity)
            }
            // Callee-module constant reference
            let saved_mod = g_cur_mod
            g_cur_mod = g_n_mod[fn_node]
            let nid = mod_resolve_local_sym(g_cur_mod, sym)
            let rmod = g_res_mod
            g_cur_mod = saved_mod
            if nid >= 0 && g_n_kind[nid] == NK_CONST {
                let s2 = g_cur_mod
                g_cur_mod = rmod
                let city = chk_ity_from_type_node(g_n_i0[nid])
                let v = chk_eval_req_int(g_n_i1[nid], -1, -1, -1, depth + 1)
                g_cur_mod = s2
                if g_chk_ce_ok == 0 { return 0 }
                if city != ITY_NONE {
                    if !chk_ity_val_fits(v, g_chk_ce_ity, g_chk_ce_untyped, city) {
                        g_chk_ce_ok = 0
                        return 0
                    }
                    g_chk_ce_ity = city
                    g_chk_ce_untyped = 0
                    return chk_ity_narrow(v, city)
                }
                return v
            }
            return 0
        }
        if g_chk_bind_sym > 0 && sym == g_chk_bind_sym && g_chk_bind_expr >= 0 {
            let saved_sym = g_chk_bind_sym
            let saved_expr = g_chk_bind_expr
            let saved_ity = g_chk_bind_ity
            g_chk_bind_sym = 0
            g_chk_bind_expr = -1
            g_chk_bind_ity = ITY_NONE
            let v = chk_eval_req_int(saved_expr, -1, -1, -1, depth + 1)
            g_chk_bind_sym = saved_sym
            g_chk_bind_expr = saved_expr
            g_chk_bind_ity = saved_ity
            if g_chk_ce_ok == 0 { return 0 }
            if !chk_ity_val_fits(v, g_chk_ce_ity, g_chk_ce_untyped, saved_ity) {
                g_chk_ce_ok = 0
                return 0
            }
            g_chk_ce_ity = saved_ity
            g_chk_ce_untyped = 0
            return chk_ity_narrow(v, saved_ity)
        }
        let idx = loc_find_sym(sym)
        if idx >= 0 {
            if (g_loc_flags[idx] & LF_HAS_CONST) != 0 {
                g_chk_ce_ok = 1
                g_chk_ce_ity = g_loc_ity[idx]
                g_chk_ce_untyped = 0
                return g_loc_const[idx]
            }
            return 0
        }
        let nid = mod_resolve_local_sym(g_cur_mod, sym)
        if nid >= 0 && g_n_kind[nid] == NK_CONST {
            let saved_mod = g_cur_mod
            g_cur_mod = g_res_mod
            let city = chk_ity_from_type_node(g_n_i0[nid])
            let v = chk_eval_req_int(g_n_i1[nid], -1, -1, -1, depth + 1)
            g_cur_mod = saved_mod
            if g_chk_ce_ok == 0 { return 0 }
            if city != ITY_NONE {
                if !chk_ity_val_fits(v, g_chk_ce_ity, g_chk_ce_untyped, city) {
                    g_chk_ce_ok = 0
                    return 0
                }
                g_chk_ce_ity = city
                g_chk_ce_untyped = 0
                return chk_ity_narrow(v, city)
            }
            return v
        }
        return 0
    }
    if k == NK_CAST {
        let dst_ty_node: i64 = g_n_i1[e]
        if chk_ty_from_type_node(dst_ty_node) != TY_INT { return 0 }
        let v = chk_eval_req_int(g_n_i0[e], fn_node, call_e, recv, depth + 1)
        if g_chk_ce_ok == 0 { return 0 }
        let dity = chk_ity_from_type_node(dst_ty_node)
        g_chk_ce_ity = dity
        g_chk_ce_untyped = 0
        return chk_ity_narrow(v, dity)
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
        let inner: i64 = g_n_i1[e]
        let i64_min: i64 = -9223372036854775807 - 1
        if op == UOP_NEG && inner >= 0 && g_n_kind[inner] == NK_LIT_INT {
            let sf: i64 = g_n_sym1[inner]
            let ity = if sf > 0 { chk_ity_from_sym(sf) } else { ITY_NONE }
            let mag: i64 = g_n_i0[inner]
            if chk_ity_is_unsigned(ity) {
                if mag != 0 { return 0 }
                g_chk_ce_ok = 1; g_chk_ce_ity = ity; g_chk_ce_untyped = 0; return 0
            }
            if mag == 0 {
                g_chk_ce_ok = 1; g_chk_ce_ity = ity; g_chk_ce_untyped = 0; return 0
            }
            if ity == ITY_NONE {
                if mag == i64_min { g_chk_ce_ok = 1; g_chk_ce_ity = ITY_NONE; g_chk_ce_untyped = 0; return i64_min }
                if mag < 0 { return 0 }
                g_chk_ce_ok = 1; g_chk_ce_ity = ITY_NONE; g_chk_ce_untyped = 0; return 0 - mag
            }
            if mag < 0 { return 0 }
            var ok = false
            if ity == ITY_I8 { ok = mag <= 128 }
            else if ity == ITY_I16 { ok = mag <= 32768 }
            else if ity == ITY_I32 { ok = mag <= 2147483648 }
            if !ok { return 0 }
            g_chk_ce_ok = 1; g_chk_ce_ity = ity; g_chk_ce_untyped = 0; return 0 - mag
        }
        if op != UOP_NEG && op != UOP_BITNOT { return 0 }
        let v = chk_eval_req_int(inner, fn_node, call_e, recv, depth + 1)
        if g_chk_ce_ok == 0 { return 0 }
        let ity = g_chk_ce_ity
        if op == UOP_NEG {
            if chk_ity_is_unsigned(ity) {
                if v != 0 { g_chk_ce_ok = 0; return 0 }
                g_chk_ce_untyped = 0
                return 0
            }
            if v == i64_min { g_chk_ce_ok = 0; return 0 }
            let res = 0 - v
            if ity != ITY_NONE && res != chk_ity_narrow(res, ity) { g_chk_ce_ok = 0; return 0 }
            g_chk_ce_untyped = 0
            return res
        }
        // UOP_BITNOT
        g_chk_ce_untyped = 0
        return chk_ity_narrow(~v, ity)
    }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        let le: i64 = g_n_i1[e]
        let re: i64 = g_n_i2[e]
        let lv = chk_eval_req_int(le, fn_node, call_e, recv, depth + 1)
        if g_chk_ce_ok == 0 { return 0 }
        let lity = g_chk_ce_ity
        let luntyped = g_chk_ce_untyped
        let rv = chk_eval_req_int(re, fn_node, call_e, recv, depth + 1)
        if g_chk_ce_ok == 0 { return 0 }
        let rity = g_chk_ce_ity
        let runtyped = g_chk_ce_untyped
        let ity = chk_combine_req_ity(op, le, lity, luntyped, re, rity, runtyped)
        if ity < 0 { g_chk_ce_ok = 0; return 0 }
        if luntyped != 0 && !chk_ity_val_fits(lv, lity, luntyped, ity) { g_chk_ce_ok = 0; return 0 }
        if op != BOP_SHL && op != BOP_SHR && runtyped != 0 && !chk_ity_val_fits(rv, rity, runtyped, ity) {
            g_chk_ce_ok = 0
            return 0
        }
        let is_u = chk_ity_is_unsigned(ity)
        let i64_min: i64 = -9223372036854775807 - 1
        let i64_max: i64 = 0x7FFFFFFFFFFFFFFF
        var res: i64 = 0
        if op == BOP_ADD {
            if ity == ITY_U64 {
                res = bits.add_wrap(lv, rv)
                if bits.ult(res, lv) { g_chk_ce_ok = 0; return 0 }
            } else {
                if (lv > 0 && rv > i64_max - lv) || (lv < 0 && rv < i64_min - lv) { g_chk_ce_ok = 0; return 0 }
                res = lv + rv
                if ity != ITY_NONE && res != chk_ity_narrow(res, ity) { g_chk_ce_ok = 0; return 0 }
            }
        } else if op == BOP_SUB {
            if ity == ITY_U64 {
                if bits.ult(lv, rv) { g_chk_ce_ok = 0; return 0 }
                res = bits.sub_wrap(lv, rv)
            } else {
                if (rv < 0 && lv > i64_max + rv) || (rv > 0 && lv < i64_min + rv) { g_chk_ce_ok = 0; return 0 }
                res = lv - rv
                if ity != ITY_NONE && res != chk_ity_narrow(res, ity) { g_chk_ce_ok = 0; return 0 }
            }
        } else if op == BOP_MUL {
            if ity == ITY_U64 {
                if bits.mul_u128_hi(lv, rv) != 0 { g_chk_ce_ok = 0; return 0 }
                res = bits.mul_wrap(lv, rv)
            } else {
                res = bits.mul_wrap(lv, rv)
                if lv != 0 && ((lv == -1 && rv == i64_min) || (rv == -1 && lv == i64_min) || (res / lv != rv)) {
                    g_chk_ce_ok = 0
                    return 0
                }
                if ity != ITY_NONE && res != chk_ity_narrow(res, ity) { g_chk_ce_ok = 0; return 0 }
            }
        } else if op == BOP_DIV {
            if rv == 0 { g_chk_ce_ok = 0; return 0 }
            if is_u {
                res = bits.udiv(lv, rv)
            } else {
                let tmin: i64 = if ity == ITY_I8 { -128 }
                    else if ity == ITY_I16 { -32768 }
                    else if ity == ITY_I32 { -2147483648 }
                    else { i64_min }
                if lv == tmin && rv == -1 { g_chk_ce_ok = 0; return 0 }
                res = lv / rv
            }
        } else if op == BOP_MOD {
            if rv == 0 { g_chk_ce_ok = 0; return 0 }
            if is_u {
                res = bits.urem(lv, rv)
            } else {
                let tmin: i64 = if ity == ITY_I8 { -128 }
                    else if ity == ITY_I16 { -32768 }
                    else if ity == ITY_I32 { -2147483648 }
                    else { i64_min }
                if lv == tmin && rv == -1 { g_chk_ce_ok = 0; return 0 }
                res = lv % rv
            }
        } else if op == BOP_SHL {
            let w = chk_ity_bits(ity)
            if (rity == ITY_U64 && !bits.ult(rv, w)) || (rity != ITY_U64 && (rv < 0 || rv >= w)) {
                g_chk_ce_ok = 0
                return 0
            }
            res = chk_ity_narrow(lv << rv, ity)
        } else if op == BOP_SHR {
            let w = chk_ity_bits(ity)
            if (rity == ITY_U64 && !bits.ult(rv, w)) || (rity != ITY_U64 && (rv < 0 || rv >= w)) {
                g_chk_ce_ok = 0
                return 0
            }
            res = if is_u { bits.lshr(lv, rv) } else { lv >> rv }
            res = chk_ity_narrow(res, ity)
        } else if op == BOP_BITAND {
            res = chk_ity_narrow(lv & rv, ity)
        } else if op == BOP_BITOR {
            res = chk_ity_narrow(lv | rv, ity)
        } else if op == BOP_BITXOR {
            res = chk_ity_narrow(lv ^ rv, ity)
        } else {
            g_chk_ce_ok = 0
            return 0
        }
        g_chk_ce_ity = ity
        g_chk_ce_untyped = 0
        g_chk_ce_ok = 1
        return res
    }
    0
}

fn chk_req_expr_flags(e: i64, depth: i64) -> i64 {
    if e < 0 || depth > 12 { return 0 }
    let cv = chk_eval_req_int(e, -1, -1, -1, depth)
    if g_chk_ce_ok != 0 {
        if g_chk_ce_ity == ITY_U64 {
            if cv == 0 { return LF_NONNEG }
            if cv > 0 { return LF_NONNEG | LF_POS | LF_NONZERO }
            return LF_NONZERO
        }
        if cv > 0 { return LF_NONNEG | LF_POS | LF_NONZERO }
        if cv == 0 { return LF_NONNEG }
        return LF_NONZERO
    }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH {
        let idx = loc_find_sym(g_n_sym0[e])
        if idx >= 0 {
            var fl: i64 = g_loc_flags[idx] & (LF_NONNEG | LF_POS | LF_NONZERO)
            let lity: i64 = g_loc_ity[idx]
            if lity == ITY_U8 || lity == ITY_U16 || lity == ITY_U32 { fl = fl | LF_NONNEG }
            return fl
        }
        return 0
    }
    if k == NK_METHOD_CALL && g_n_sym0[e] == SYM_LEN {
        if chk_is_builtin_len_call(e) { return LF_NONNEG }
        return 0
    }
    if k == NK_CAST {
        let dst_ty_node: i64 = g_n_i1[e]
        if chk_ty_from_type_node(dst_ty_node) != TY_INT { return 0 }
        let dity = chk_ity_from_type_node(dst_ty_node)
        var fl: i64 = 0
        if dity == ITY_U8 || dity == ITY_U16 || dity == ITY_U32 { fl = LF_NONNEG }
        let src_e: i64 = g_n_i0[e]
        if chk_infer_expr_ty(src_e) != TY_INT { return fl }
        let sity = chk_infer_req_ity(src_e, -1, depth + 1)
        if chk_cast_is_widening(sity, dity) {
            return fl | chk_req_expr_flags(src_e, depth + 1)
        }
        if (sity == ITY_NONE && dity == ITY_U64) || (sity == ITY_U64 && dity == ITY_NONE) {
            let sfl = chk_req_expr_flags(src_e, depth + 1)
            if (sfl & LF_NONNEG) != 0 { return fl | sfl }
            if (sfl & LF_NONZERO) != 0 { return fl | LF_NONZERO }
        }
        return fl
    }
    if k == NK_BINARY && g_n_i0[e] == BOP_ADD {
        let bl: i64 = g_n_i1[e]
        let br: i64 = g_n_i2[e]
        // Only prove positive sum when overflow is impossible (e.g. builtin container `.len() + small_pos_const`)
        let lc = chk_eval_req_int(bl, -1, -1, -1, depth + 1)
        let lok = g_chk_ce_ok
        let lity = g_chk_ce_ity
        let rc = chk_eval_req_int(br, -1, -1, -1, depth + 1)
        let rok = g_chk_ce_ok
        let rity = g_chk_ce_ity
        if chk_is_builtin_len_call(bl) && rok != 0 && rity != ITY_U64 && rc >= 1 && rc <= SAFE_STEP_MAX {
            return LF_NONNEG | LF_POS | LF_NONZERO
        }
        if chk_is_builtin_len_call(br) && lok != 0 && lity != ITY_U64 && lc >= 1 && lc <= SAFE_STEP_MAX {
            return LF_NONNEG | LF_POS | LF_NONZERO
        }
    }
    0
}

fn chk_adapt_flags_for_ity(fl: i64, src_ity: i64, dst_ity: i64) -> i64 {
    var base: i64 = if dst_ity == ITY_U8 || dst_ity == ITY_U16 || dst_ity == ITY_U32 { LF_NONNEG } else { 0 }
    if chk_cast_is_widening(src_ity, dst_ity) { return base | fl }
    if (src_ity == ITY_NONE && dst_ity == ITY_U64) || (src_ity == ITY_U64 && dst_ity == ITY_NONE) {
        if (fl & LF_NONNEG) != 0 { return base | fl }
        if (fl & LF_NONZERO) != 0 { return base | LF_NONZERO }
    }
    base
}

fn chk_eval_precond(req: i64, fn_node: i64, call_e: i64, recv: i64) -> i64 {
    if req < 0 { return REQ_UNKNOWN }
    let k: i64 = g_n_kind[req]
    if k == NK_LIT_BOOL {
        return if g_n_i0[req] != 0 { REQ_PROVED } else { REQ_VIOLATED }
    }
    if k == NK_PATH {
        let s = chk_subst_req_expr(req, fn_node, call_e, recv)
        if s >= 0 && g_n_kind[s] == NK_LIT_BOOL {
            return if g_n_i0[s] != 0 { REQ_PROVED } else { REQ_VIOLATED }
        }
        return REQ_UNKNOWN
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
    let lity = g_chk_ce_ity
    let luntyped = g_chk_ce_untyped
    let rv = chk_eval_req_int(rhs, fn_node, call_e, recv, 0)
    let rok = g_chk_ce_ok
    let rity = g_chk_ce_ity
    let runtyped = g_chk_ce_untyped
    if lok != 0 && rok != 0 {
        let cmp_ity = chk_combine_req_ity(op, lhs, lity, luntyped, rhs, rity, runtyped)
        if cmp_ity < 0 { return REQ_UNKNOWN }
        if luntyped != 0 && !chk_ity_val_fits(lv, lity, luntyped, cmp_ity) { return REQ_UNKNOWN }
        if runtyped != 0 && !chk_ity_val_fits(rv, rity, runtyped, cmp_ity) { return REQ_UNKNOWN }
        var sat = false
        if op == BOP_EQ { sat = lv == rv }
        else if op == BOP_NE { sat = lv != rv }
        else if chk_ity_is_unsigned(cmp_ity) {
            let i64_min: i64 = -9223372036854775807 - 1
            let ul = lv ^ i64_min
            let ur = rv ^ i64_min
            if op == BOP_LT { sat = ul < ur }
            else if op == BOP_LE { sat = ul <= ur }
            else if op == BOP_GT { sat = ul > ur }
            else if op == BOP_GE { sat = ul >= ur }
        } else {
            if op == BOP_LT { sat = lv < rv }
            else if op == BOP_LE { sat = lv <= rv }
            else if op == BOP_GT { sat = lv > rv }
            else if op == BOP_GE { sat = lv >= rv }
        }
        return if sat { REQ_PROVED } else { REQ_VIOLATED }
    }

    let sl = chk_subst_req_expr(lhs, fn_node, call_e, recv)
    let sr = chk_subst_req_expr(rhs, fn_node, call_e, recv)
    let pred_lity = if lok != 0 { lity } else { chk_infer_req_ity(lhs, fn_node, 0) }
    let pred_rity = if rok != 0 { rity } else { chk_infer_req_ity(rhs, fn_node, 0) }
    if sl >= 0 && sr >= 0 && g_n_kind[sl] == NK_PATH && g_n_kind[sr] == NK_PATH && g_n_sym0[sl] == g_n_sym0[sr] &&
       pred_lity == pred_rity
    {
        let sidx = loc_find_sym(g_n_sym0[sl])
        if sidx < 0 || g_loc_ty[sidx] != TY_FLOAT {
            if op == BOP_EQ || op == BOP_LE || op == BOP_GE { return REQ_PROVED }
            return REQ_VIOLATED
        }
    }

    let cmp_ity = chk_combine_req_ity(
        op, lhs, pred_lity, if lok != 0 { luntyped } else { 0 },
        rhs, pred_rity, if rok != 0 { runtyped } else { 0 }
    )
    if cmp_ity < 0 { return REQ_UNKNOWN }

    let saved_bsym = g_chk_bind_sym
    let saved_bexpr = g_chk_bind_expr
    let saved_bity = g_chk_bind_ity
    g_chk_bind_sym = 0
    g_chk_bind_expr = -1
    g_chk_bind_ity = ITY_NONE
    var lfl: i64 = 0
    if sl >= 0 && (sl != lhs || (fn_node < 0 && saved_bsym == 0)) {
        lfl = chk_req_expr_flags(sl, 0)
        if sl != lhs {
            let sl_ity = chk_infer_req_ity(sl, -1, 0)
            lfl = chk_adapt_flags_for_ity(lfl, sl_ity, pred_lity)
        }
    }
    var rfl: i64 = 0
    if sr >= 0 && (sr != rhs || (fn_node < 0 && saved_bsym == 0)) {
        rfl = chk_req_expr_flags(sr, 0)
        if sr != rhs {
            let sr_ity = chk_infer_req_ity(sr, -1, 0)
            rfl = chk_adapt_flags_for_ity(rfl, sr_ity, pred_rity)
        }
    }
    g_chk_bind_sym = saved_bsym
    g_chk_bind_expr = saved_bexpr
    g_chk_bind_ity = saved_bity

    if chk_ity_is_unsigned(cmp_ity) {
        if rok != 0 {
            if runtyped != 0 && !chk_ity_val_fits(rv, rity, runtyped, cmp_ity) { return REQ_UNKNOWN }
            if rv == 0 {
                if op == BOP_GE && chk_ity_is_unsigned(pred_lity) { return REQ_PROVED }
                if op == BOP_LT && chk_ity_is_unsigned(pred_lity) { return REQ_VIOLATED }
                if (op == BOP_NE || op == BOP_GT) && (lfl & LF_NONZERO) != 0 { return REQ_PROVED }
                if (op == BOP_EQ || op == BOP_LE) && (lfl & LF_NONZERO) != 0 { return REQ_VIOLATED }
            } else if rv == 1 {
                if op == BOP_GE && (lfl & LF_NONZERO) != 0 { return REQ_PROVED }
                if op == BOP_LT && (lfl & LF_NONZERO) != 0 { return REQ_VIOLATED }
            }
        }
        if lok != 0 {
            if luntyped != 0 && !chk_ity_val_fits(lv, lity, luntyped, cmp_ity) { return REQ_UNKNOWN }
            if lv == 0 {
                if op == BOP_LE && chk_ity_is_unsigned(pred_rity) { return REQ_PROVED }
                if op == BOP_GT && chk_ity_is_unsigned(pred_rity) { return REQ_VIOLATED }
                if (op == BOP_NE || op == BOP_LT) && (rfl & LF_NONZERO) != 0 { return REQ_PROVED }
                if (op == BOP_EQ || op == BOP_GE) && (rfl & LF_NONZERO) != 0 { return REQ_VIOLATED }
            } else if lv == 1 {
                if op == BOP_LE && (rfl & LF_NONZERO) != 0 { return REQ_PROVED }
                if op == BOP_GT && (rfl & LF_NONZERO) != 0 { return REQ_VIOLATED }
            }
        }
    } else {
        if rok != 0 {
            if runtyped != 0 && !chk_ity_val_fits(rv, rity, runtyped, cmp_ity) { return REQ_UNKNOWN }
            if rv == 0 {
                if op == BOP_NE && (lfl & LF_NONZERO) != 0 { return REQ_PROVED }
                if op == BOP_EQ && (lfl & LF_NONZERO) != 0 { return REQ_VIOLATED }
                if op == BOP_GE && (lfl & LF_NONNEG) != 0 { return REQ_PROVED }
                if op == BOP_GT && (lfl & LF_POS) != 0 { return REQ_PROVED }
                if op == BOP_LT && (lfl & LF_NONNEG) != 0 { return REQ_VIOLATED }
                if op == BOP_LE && (lfl & LF_POS) != 0 { return REQ_VIOLATED }
            } else if rv == 1 {
                if op == BOP_GE && (lfl & LF_POS) != 0 { return REQ_PROVED }
                if op == BOP_LT && (lfl & LF_POS) != 0 { return REQ_VIOLATED }
            } else if rv < 0 {
                if (op == BOP_GT || op == BOP_GE || op == BOP_NE) && (lfl & LF_NONNEG) != 0 { return REQ_PROVED }
                if (op == BOP_LT || op == BOP_LE || op == BOP_EQ) && (lfl & LF_NONNEG) != 0 { return REQ_VIOLATED }
            }
        }
        if lok != 0 {
            if luntyped != 0 && !chk_ity_val_fits(lv, lity, luntyped, cmp_ity) { return REQ_UNKNOWN }
            if lv == 0 {
                if op == BOP_NE && (rfl & LF_NONZERO) != 0 { return REQ_PROVED }
                if op == BOP_EQ && (rfl & LF_NONZERO) != 0 { return REQ_VIOLATED }
                if op == BOP_LE && (rfl & LF_NONNEG) != 0 { return REQ_PROVED }
                if op == BOP_LT && (rfl & LF_POS) != 0 { return REQ_PROVED }
                if op == BOP_GT && (rfl & LF_NONNEG) != 0 { return REQ_VIOLATED }
                if op == BOP_GE && (rfl & LF_POS) != 0 { return REQ_VIOLATED }
            } else if lv == 1 {
                if op == BOP_LE && (rfl & LF_POS) != 0 { return REQ_PROVED }
                if op == BOP_GT && (rfl & LF_POS) != 0 { return REQ_VIOLATED }
            } else if lv < 0 {
                if (op == BOP_LT || op == BOP_LE || op == BOP_NE) && (rfl & LF_NONNEG) != 0 { return REQ_PROVED }
                if (op == BOP_GT || op == BOP_GE || op == BOP_EQ) && (rfl & LF_NONNEG) != 0 { return REQ_VIOLATED }
            }
        }
    }
    if (op == BOP_LT || op == BOP_LE) && sl >= 0 && g_n_kind[sl] == NK_PATH && sr >= 0 && cmp_ity != ITY_U64 {
        let lidx = loc_find_sym(g_n_sym0[sl])
        if lidx >= 0 && g_loc_ity[lidx] != ITY_U64 {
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

fn chk_eval_pred_with_bind(pred: i64, bsym: i64, bity: i64, val_e: i64) -> i64 {
    if pred < 0 || bsym <= 0 || val_e < 0 { return REQ_UNKNOWN }
    let saved_sym = g_chk_bind_sym
    let saved_expr = g_chk_bind_expr
    let saved_ity = g_chk_bind_ity
    g_chk_bind_sym = bsym
    g_chk_bind_expr = val_e
    g_chk_bind_ity = bity
    let res = chk_eval_precond(pred, -1, -1, -1)
    g_chk_bind_sym = saved_sym
    g_chk_bind_expr = saved_expr
    g_chk_bind_ity = saved_ity
    res
}

fn chk_check_int_lit_range_ity(ity: i64, val_e: i64, err_st: i64, err_en: i64) {
    if ity == ITY_NONE || val_e < 0 { return }
    let k: i64 = g_n_kind[val_e]
    if k == NK_LIT_INT {
        if ity == ITY_U64 { return }
        let raw: i64 = g_n_i0[val_e]
        var ok = false
        if raw >= 0 {
            if ity == ITY_I8 { ok = raw <= 127 }
            else if ity == ITY_U8 { ok = raw <= 255 }
            else if ity == ITY_I16 { ok = raw <= 32767 }
            else if ity == ITY_U16 { ok = raw <= 65535 }
            else if ity == ITY_I32 { ok = raw <= 2147483647 }
            else if ity == ITY_U32 { ok = raw <= 4294967295 }
            else { ok = true }
        }
        if !ok {
            let vlbl = if raw >= 0 { str.from_i64(raw) } else { "integer" }
            let st: i64 = if g_n_start[val_e] > 0 || g_n_end[val_e] > 0 { g_n_start[val_e] } else { err_st }
            let en: i64 = if g_n_start[val_e] > 0 || g_n_end[val_e] > 0 { g_n_end[val_e] } else { err_en }
            diag_error(
                "int_literal_overflow",
                str.concat("integer literal `", str.concat(vlbl, str.concat("` is out of range for `", str.concat(chk_ity_label(ity), "`")))),
                st, en,
                "use a value in range or an explicit cast with `as`"
            )
        }
        return
    }
    if k == NK_UNARY && g_n_i0[val_e] == UOP_NEG {
        let inner: i64 = g_n_i1[val_e]
        if inner >= 0 && g_n_kind[inner] == NK_LIT_INT {
            let mag: i64 = g_n_i0[inner]
            if mag == 0 { return }
            var ok = false
            if mag > 0 {
                if ity == ITY_I8 { ok = mag <= 128 }
                else if ity == ITY_I16 { ok = mag <= 32768 }
                else if ity == ITY_I32 { ok = mag <= 2147483648 }
            }
            if !ok {
                let vlbl = if mag > 0 { str.concat("-", str.from_i64(mag)) } else { "negative integer" }
                let st: i64 = if g_n_start[val_e] > 0 || g_n_end[val_e] > 0 { g_n_start[val_e] } else { err_st }
                let en: i64 = if g_n_start[val_e] > 0 || g_n_end[val_e] > 0 { g_n_end[val_e] } else { err_en }
                diag_error(
                    "int_literal_overflow",
                    str.concat("integer literal `", str.concat(vlbl, str.concat("` is out of range for `", str.concat(chk_ity_label(ity), "`")))),
                    st, en,
                    "use a value in range or an explicit cast with `as`"
                )
            }
        }
        return
    }
    if k == NK_IF {
        let tb: i64 = g_n_i1[val_e]
        if tb >= 0 && g_n_i0[tb] >= 0 { chk_check_int_lit_range_ity(ity, g_n_i0[tb], err_st, err_en) }
        let eb: i64 = g_n_i2[val_e]
        if eb >= 0 { chk_check_int_lit_range_ity(ity, eb, err_st, err_en) }
        return
    }
    if k == NK_BLOCK {
        if g_n_i0[val_e] >= 0 { chk_check_int_lit_range_ity(ity, g_n_i0[val_e], err_st, err_en) }
    }
}

fn chk_check_int_lit_range_ty(ty_node: i64, val_e: i64, err_st: i64, err_en: i64) {
    if ty_node < 0 || val_e < 0 { return }
    let t = chk_unwrap_type_alias(ty_node)
    let k: i64 = g_n_kind[t]
    if k == NK_TY_REF { chk_check_int_lit_range_ty(g_n_i1[t], val_e, err_st, err_en); return }
    if k == NK_TY_REFINED { chk_check_int_lit_range_ty(g_n_i0[t], val_e, err_st, err_en); return }
    if k == NK_TY_TUPLE && g_n_kind[val_e] == NK_TUPLE {
        let n = ast_clen(t)
        let m = ast_clen(val_e)
        var i: i64 = 0
        while i < n && i < m {
            chk_check_int_lit_range_ty(ast_child(t, i), ast_child(val_e, i), err_st, err_en)
            i += 1
        }
        return
    }
    let ity = chk_ity_from_type_node(t)
    if ity != ITY_NONE {
        chk_check_int_lit_range_ity(ity, val_e, err_st, err_en)
    }
}

fn chk_check_refinement(rty: i64, val_e: i64, site_node: i64, ctx_prefix: str) {
    if rty < 0 || val_e < 0 { return }
    let pred: i64 = g_n_i1[rty]
    if pred < 0 { return }
    g_refine_checked.insert(rty)
    let bsym: i64 = g_n_sym0[rty]
    let bity: i64 = chk_ity_from_type_node(g_n_i0[rty])
    var res: i64 = REQ_UNKNOWN
    if g_n_kind[val_e] == NK_PATH {
        let idx = loc_find_sym(g_n_sym0[val_e])
        if idx >= 0 && g_loc_refine[idx] == rty {
            res = REQ_PROVED
        }
    }
    if res == REQ_UNKNOWN {
        res = chk_eval_pred_with_bind(pred, bsym, bity, val_e)
    }
    if res == REQ_PROVED {
        g_proved_refines += 1
    } else if res == REQ_VIOLATED {
        g_refine_unproved.insert(rty)
        if site_node >= 0 { g_refine_unproved.insert(site_node) }
        diag_error(
            "refinement_violated",
            str.concat(ctx_prefix, "value violates refinement type predicate"),
            g_n_start[val_e], g_n_end[val_e],
            "ensure the value satisfies the refinement predicate"
        )
    } else {
        g_refine_unproved.insert(rty)
        if site_node >= 0 { g_refine_unproved.insert(site_node) }
    }
}

fn chk_mark_fn_refines_unproved(fn_node: i64) {
    if fn_node < 0 || g_n_kind[fn_node] != NK_FN { return }
    let fcl = ast_clen(fn_node)
    var i: i64 = 0
    while i < fcl {
        let ch = ast_child(fn_node, i)
        if g_n_kind[ch] == NK_PARAM {
            let rty = chk_refine_from_type_node(g_n_i1[ch])
            if rty >= 0 {
                g_refine_unproved.insert(rty)
                g_refine_unproved.insert(ch)
            }
        }
        i += 1
    }
}

const CHK_CTX_ASSIGN: i64       = 1
const CHK_CTX_FIELD_ASSIGN: i64 = 2
const CHK_CTX_ARG: i64          = 3
const CHK_CTX_MARG: i64         = 4
const CHK_CTX_FIELD_INIT: i64   = 5

@cold
fn chk_fmt_ctx(kind: i64, s0: i64, s1: i64) -> str {
    if kind == CHK_CTX_ASSIGN {
        return str.concat("assignment to `", str.concat(sym_str(s0), "`: "))
    }
    if kind == CHK_CTX_FIELD_ASSIGN {
        return str.concat("assignment to field `", str.concat(sym_str(s0), "`: "))
    }
    if kind == CHK_CTX_ARG {
        return str.concat("argument type mismatch for `", str.concat(sym_str(s0), "`: "))
    }
    if kind == CHK_CTX_MARG {
        let lbl = if s0 > 0 { str.concat(sym_str(s0), str.concat(".", sym_str(s1))) } else { sym_str(s1) }
        return str.concat("argument type mismatch for `", str.concat(lbl, "`: "))
    }
    if kind == CHK_CTX_FIELD_INIT {
        return str.concat("field `", str.concat(sym_str(s0), str.concat("` of struct `", str.concat(sym_str(s1), "`: "))))
    }
    "type mismatch: "
}

fn chk_check_value_lazy(
    exp_ty: i64, exp_tnode: i64, exp_tup: i64, exp_ity: i64, exp_ty_node: i64,
    act_ty: i64, act_tnode: i64, act_tup: i64, act_ity: i64, val_e: i64,
    site_node: i64, ctx_kind: i64, ctx_s0: i64, ctx_s1: i64, err_st: i64, err_en: i64
) {
    if exp_ty != TY_ANY && act_ty != TY_ANY {
        if exp_ty != act_ty {
            let pfx = chk_fmt_ctx(ctx_kind, ctx_s0, ctx_s1)
            diag_error(
                "type_mismatch",
                str.concat(pfx, str.concat("expected `", str.concat(chk_type_label_full(exp_ty, exp_tnode, exp_tup), str.concat("`, found `", str.concat(chk_type_label_full(act_ty, act_tnode, act_tup), "`"))))),
                err_st, err_en, ""
            )
            return
        }
        if exp_ty == TY_INT && exp_ity != ITY_NONE && act_ity != ITY_NONE && exp_ity != act_ity {
            let pfx = chk_fmt_ctx(ctx_kind, ctx_s0, ctx_s1)
            diag_error(
                "type_mismatch",
                str.concat(pfx, str.concat("expected `", str.concat(chk_ity_label(exp_ity), str.concat("`, found `", str.concat(chk_ity_label(act_ity), "`"))))),
                err_st, err_en,
                "use an explicit cast with `as`"
            )
            return
        }
        if exp_ty == TY_NAMED {
            if exp_tnode != TNODE_NONE && act_tnode != TNODE_NONE && !chk_tnodes_same(exp_tnode, act_tnode) {
                let pfx = chk_fmt_ctx(ctx_kind, ctx_s0, ctx_s1)
                diag_error(
                    "type_mismatch",
                    str.concat(pfx, str.concat("expected `", str.concat(chk_type_label_full(exp_ty, exp_tnode, exp_tup), str.concat("`, found `", str.concat(chk_type_label_full(act_ty, act_tnode, act_tup), "`"))))),
                    err_st, err_en, ""
                )
                return
            }
            if exp_tup > 0 && act_tup > 0 && !chk_tup_compat(exp_tup, act_tup) {
                let pfx = chk_fmt_ctx(ctx_kind, ctx_s0, ctx_s1)
                diag_error(
                    "type_mismatch",
                    str.concat(pfx, str.concat("expected `", str.concat(chk_tup_label(exp_tup), str.concat("`, found `", str.concat(chk_tup_label(act_tup), "`"))))),
                    err_st, err_en, ""
                )
                return
            }
        }
    }
    if val_e >= 0 {
        if exp_ty_node >= 0 {
            chk_check_int_lit_range_ty(exp_ty_node, val_e, err_st, err_en)
            let rty = chk_refine_from_type_node(exp_ty_node)
            if rty >= 0 {
                chk_check_refinement(rty, val_e, site_node, chk_fmt_ctx(ctx_kind, ctx_s0, ctx_s1))
            }
        } else if exp_ity != ITY_NONE {
            chk_check_int_lit_range_ity(exp_ity, val_e, err_st, err_en)
        }
    }
}

fn chk_check_value_against_type(
    exp_ty: i64, exp_tnode: i64, exp_tup: i64, exp_ity: i64, exp_ty_node: i64,
    act_ty: i64, act_tnode: i64, act_tup: i64, act_ity: i64, val_e: i64,
    site_node: i64, msg_prefix: str, err_st: i64, err_en: i64
) {
    if exp_ty != TY_ANY && act_ty != TY_ANY {
        if exp_ty != act_ty {
            diag_error(
                "type_mismatch",
                str.concat(msg_prefix, str.concat("expected `", str.concat(chk_type_label_full(exp_ty, exp_tnode, exp_tup), str.concat("`, found `", str.concat(chk_type_label_full(act_ty, act_tnode, act_tup), "`"))))),
                err_st, err_en, ""
            )
            return
        }
        if exp_ty == TY_INT && exp_ity != ITY_NONE && act_ity != ITY_NONE && exp_ity != act_ity {
            diag_error(
                "type_mismatch",
                str.concat(msg_prefix, str.concat("expected `", str.concat(chk_ity_label(exp_ity), str.concat("`, found `", str.concat(chk_ity_label(act_ity), "`"))))),
                err_st, err_en,
                "use an explicit cast with `as`"
            )
            return
        }
        if exp_ty == TY_NAMED {
            if exp_tnode != TNODE_NONE && act_tnode != TNODE_NONE && !chk_tnodes_same(exp_tnode, act_tnode) {
                diag_error(
                    "type_mismatch",
                    str.concat(msg_prefix, str.concat("expected `", str.concat(chk_type_label_full(exp_ty, exp_tnode, exp_tup), str.concat("`, found `", str.concat(chk_type_label_full(act_ty, act_tnode, act_tup), "`"))))),
                    err_st, err_en, ""
                )
                return
            }
            if exp_tup > 0 && act_tup > 0 && !chk_tup_compat(exp_tup, act_tup) {
                diag_error(
                    "type_mismatch",
                    str.concat(msg_prefix, str.concat("expected `", str.concat(chk_tup_label(exp_tup), str.concat("`, found `", str.concat(chk_tup_label(act_tup), "`"))))),
                    err_st, err_en, ""
                )
                return
            }
        }
    }
    if val_e >= 0 {
        if exp_ty_node >= 0 {
            chk_check_int_lit_range_ty(exp_ty_node, val_e, err_st, err_en)
            let rty = chk_refine_from_type_node(exp_ty_node)
            if rty >= 0 {
                chk_check_refinement(rty, val_e, site_node, msg_prefix)
            }
        } else if exp_ity != ITY_NONE {
            chk_check_int_lit_range_ity(exp_ity, val_e, err_st, err_en)
        }
    }
}

fn chk_check_variant_call(en_node: i64, vnode: i64, call_e: i64, label: str) {
    let expected: i64 = g_n_i0[vnode]
    let nargs = ast_clen(call_e)
    if nargs != expected {
        diag_error(
            "arity_mismatch",
            str.concat("enum variant `", str.concat(label, str.concat("` expects ", str.concat(str.from_i64(expected), str.concat(" argument(s), got ", str.from_i64(nargs)))))),
            g_n_start[call_e], g_n_end[call_e], ""
        )
    }
    let nf = ast_clen(vnode)
    var vprov: i64 = 0
    var varena: i64 = if g_cur_arena_depth > 0 && expected > 0 { g_cur_arena_depth } else { 0 }
    var i: i64 = 0
    while i < nargs {
        let arg = ast_child(call_e, i)
        let aval: i64 = g_n_i0[arg]
        let aty = check_expr(aval, false)
        let atnode = g_chk_last_tnode
        let atup = g_chk_last_tup
        let aity = g_chk_last_ity
        let aprov = g_chk_last_prov
        let aarena = g_chk_last_arena
        if aprov != 0 { vprov = prov_union(vprov, aprov) }
        if aarena > varena { varena = aarena }
        if i < nf {
            let fnode = ast_child(vnode, i)
            let fty: i64 = g_n_i0[fnode]
            chk_check_value_against_type(
                chk_ty_from_type_node(fty), chk_tnode_from_type_node(fty),
                chk_tup_from_type_node(fty), chk_ity_from_type_node(fty), fty,
                aty, atnode, atup, aity, aval, arg,
                str.concat("payload argument type mismatch for `", str.concat(label, "`: ")),
                g_n_start[aval], g_n_end[aval]
            )
        }
        i += 1
    }
    g_chk_last_prov = vprov
    g_chk_last_arena = varena
}

fn chk_pat_is_irrefutable(pat: i64) -> bool {
    if pat < 0 { return true }
    let pk: i64 = g_n_kind[pat]
    if pk == NK_PAT_WILD { return true }
    if pk == NK_PAT_IDENT {
        let sym: i64 = g_n_sym0[pat]
        if sym == SYM_UNDERSCORE { return true }
        let id = mod_resolve_local_sym(g_cur_mod, sym)
        if id >= 0 && g_n_kind[id] == NK_CONST { return false }
        if mod_resolve_variant_sym(g_cur_mod, sym) >= 0 { return false }
        return true
    }
    if pk == NK_PAT_TUPLE {
        let n = ast_clen(pat)
        var i: i64 = 0
        while i < n {
            if !chk_pat_is_irrefutable(ast_child(pat, i)) { return false }
            i += 1
        }
        return true
    }
    false
}

fn chk_mark_enum_pat(pat: i64, en_node: i64, mut covered: Vec) -> bool {
    if pat < 0 { return false }
    let pk: i64 = g_n_kind[pat]
    if pk == NK_PAT_WILD { return true }
    if pk == NK_PAT_OR {
        let n = ast_clen(pat)
        var i: i64 = 0
        var catch_all = false
        while i < n {
            if chk_mark_enum_pat(ast_child(pat, i), en_node, mut covered) { catch_all = true }
            i += 1
        }
        return catch_all
    }
    if pk == NK_PAT_IDENT {
        let sym: i64 = g_n_sym0[pat]
        if sym == SYM_UNDERSCORE { return true }
        let id = mod_resolve_local_sym(g_cur_mod, sym)
        if id >= 0 && g_n_kind[id] == NK_CONST { return false }
        let nv = ast_clen(en_node)
        var vi: i64 = 0
        while vi < nv {
            if g_n_sym0[ast_child(en_node, vi)] == sym {
                covered[vi] = 1
                return false
            }
            vi += 1
        }
        if mod_resolve_variant_sym(g_cur_mod, sym) >= 0 { return false }
        return true
    }
    if pk == NK_PAT_VARIANT {
        let vsym: i64 = g_n_sym0[pat]
        let full_sym: i64 = g_n_sym1[pat]
        if full_sym != vsym && full_sym > 0 {
            let full = sym_str(full_sym)
            let d1 = str.find(full, ".")
            if d1 > 0 {
                let seg0 = sym_intern_str(str.slice(full, 0, d1))
                let rest = str.slice(full, d1 + 1, str.len(full))
                let d2 = str.find(rest, ".")
                var pat_en: i64 = -1
                if d2 > 0 {
                    let tmod = mod_resolve_alias_sym(g_cur_mod, seg0)
                    if tmod >= 0 {
                        let m = mod_resolve_member_sym(tmod, sym_intern_str(str.slice(rest, 0, d2)))
                        if m >= 0 && g_n_kind[m] == NK_ENUM { pat_en = m }
                    }
                } else {
                    let m = mod_resolve_local_sym(g_cur_mod, seg0)
                    if m >= 0 && g_n_kind[m] == NK_ENUM { pat_en = m }
                }
                if pat_en >= 0 && pat_en != en_node { return false }
            }
        }
        let nsub = ast_clen(pat)
        var si: i64 = 0
        while si < nsub {
            if !chk_pat_is_irrefutable(ast_child(pat, si)) { return false }
            si += 1
        }
        let nv = ast_clen(en_node)
        var vi: i64 = 0
        while vi < nv {
            if g_n_sym0[ast_child(en_node, vi)] == vsym {
                covered[vi] = 1
                return false
            }
            vi += 1
        }
    }
    false
}

fn chk_check_enum_exhaustiveness(match_e: i64, en_node: i64) {
    let nv = ast_clen(en_node)
    if nv <= 0 { return }
    var covered = Vec.with_capacity(nv)
    var vi: i64 = 0
    while vi < nv { covered.push(0); vi += 1 }
    let narms = ast_clen(match_e)
    var ai: i64 = 0
    var has_catch_all = false
    while ai < narms {
        let arm = ast_child(match_e, ai)
        if g_n_i1[arm] < 0 {
            if chk_mark_enum_pat(g_n_i0[arm], en_node, mut covered) {
                has_catch_all = true
                break
            }
        }
        ai += 1
    }
    if has_catch_all { return }
    var sb = StringBuilder.with_capacity(64)
    var missing: i64 = 0
    let ename = sym_str(g_n_sym0[en_node])
    vi = 0
    while vi < nv {
        if covered[vi] == 0 {
            if missing > 0 { sb.push_str(", ") }
            sb.push_byte(96)
            sb.push_str(ename)
            sb.push_byte(46)
            sb.push_str(sym_str(g_n_sym0[ast_child(en_node, vi)]))
            sb.push_byte(96)
            missing += 1
        }
        vi += 1
    }
    if missing > 0 {
        diag_error(
            "non_exhaustive_match",
            str.concat("non-exhaustive `match` on enum `", str.concat(ename, str.concat("`: missing variant(s) ", sb.finish()))),
            g_n_start[match_e], g_n_end[match_e],
            "cover all enum variants or add a wildcard `_` arm"
        )
    }
}

fn chk_check_fn_ensures(rv: i64, st: i64, en: i64) {
    if g_cur_fn_has_ens == 0 || g_cur_fn_node < 0 { return }
    if rv < 0 {
        g_ens_unproved_fns.insert(g_cur_fn_node)
        return
    }
    let fcl = ast_clen(g_cur_fn_node)
    var ci: i64 = 0
    while ci < fcl {
        let ch = ast_child(g_cur_fn_node, ci)
        if g_n_kind[ch] == NK_CLAUSE_ENS {
            let res = chk_eval_pred_with_bind(g_n_i0[ch], CS_RESULT, g_cur_fn_ret_ity, rv)
            if res == REQ_VIOLATED {
                g_ens_unproved_fns.insert(g_cur_fn_node)
                diag_error(
                    "postcondition_violated",
                    str.concat("return value in `", str.concat(sym_str(g_n_sym0[g_cur_fn_node]), "` violates `ensures` postcondition")),
                    st, en,
                    "ensure every return path satisfies the function's `ensures` clause"
                )
            } else if res == REQ_UNKNOWN {
                g_ens_unproved_fns.insert(g_cur_fn_node)
            }
        }
        ci += 1
    }
}

// ---------------------------------------------------------------------------
// Statement & Expression Checking (Single-Pass Bottom-Up Type Propagation!)
// ---------------------------------------------------------------------------
fn check_block_with_void(blk: i64, discard_tail: bool) -> i64 {
    let is_tail = g_chk_checking_tail
    let in_ret = g_chk_in_ret_pos
    if is_tail != 0 { g_chk_checking_tail = 0 }
    if in_ret != 0 { g_chk_in_ret_pos = 0 }
    g_chk_last_tn = 0
    g_chk_last_tnode = 0
    g_chk_last_tup = 0
    g_chk_last_ity = 0
    g_chk_last_prov = 0
    g_chk_last_arena = 0
    g_chk_last_is_ref_val = 0
    g_chk_last_is_mut = 0
    if blk < 0 { return TY_ANY }
    let mark = g_loc_flags.len()
    g_cur_blk_depth += 1
    let n = ast_clen(blk)
    var i: i64 = 0
    while i < n {
        check_stmt(ast_child(blk, i))
        i += 1
    }
    var tail_ty: i64 = TY_ANY
    var tail_tn: i64 = 0
    var tail_tnode: i64 = 0
    var tail_tup: i64 = 0
    var tail_ity: i64 = 0
    var tail_prov: i64 = 0
    var tail_arena: i64 = 0
    var tail_is_ref: i64 = 0
    var tail_is_mut: i64 = 0
    let tail: i64 = g_n_i0[blk]
    if tail >= 0 {
        g_chk_checking_tail = is_tail
        g_chk_in_ret_pos = if !discard_tail { in_ret } else { 0 }
        tail_ty = check_expr(tail, discard_tail)
        g_chk_checking_tail = 0
        g_chk_in_ret_pos = 0
        tail_tn = g_chk_last_tn
        tail_tnode = g_chk_last_tnode
        tail_tup = g_chk_last_tup
        tail_ity = g_chk_last_ity
        tail_prov = g_chk_last_prov
        tail_arena = g_chk_last_arena
        tail_is_ref = g_chk_last_is_ref_val
        tail_is_mut = g_chk_last_is_mut
        if !discard_tail && tail_prov != 0 {
            tail_prov = prov_escape_inner_locals(tail_prov, mark)
        }
    }
    g_cur_blk_depth -= 1
    loc_truncate(mark)
    g_chk_last_tn = tail_tn
    g_chk_last_tnode = tail_tnode
    g_chk_last_tup = tail_tup
    g_chk_last_ity = tail_ity
    g_chk_last_prov = tail_prov
    g_chk_last_arena = tail_arena
    g_chk_last_is_ref_val = tail_is_ref
    g_chk_last_is_mut = tail_is_mut
    tail_ty
}

@inline
fn check_block(blk: i64) -> i64 {
    check_block_with_void(blk, false)
}

fn chk_init_dbm_flags(val_e: i64, var_ty: i64, var_ity: i64, base_fl: i64) -> i64 {
    g_chk_init_cval = 0
    if var_ty != TY_INT && var_ty != TY_ANY { return base_fl }
    var fl: i64 = base_fl
    if var_ity == ITY_U8 || var_ity == ITY_U16 || var_ity == ITY_U32 {
        fl = fl | LF_NONNEG
    }
    if val_e < 0 { return fl }
    let vk: i64 = g_n_kind[val_e]
    if vk == NK_LIT_INT || (vk == NK_UNARY && g_n_i0[val_e] == UOP_NEG) || vk == NK_CAST {
        let cv = chk_eval_req_int(val_e, -1, -1, -1, 0)
        if g_chk_ce_ok != 0 && chk_ity_val_fits(cv, g_chk_ce_ity, g_chk_ce_untyped, var_ity) {
            let nv = chk_ity_narrow(cv, var_ity)
            g_chk_init_cval = nv
            fl = fl | LF_HAS_CONST
            if var_ity == ITY_U64 {
                if nv == 0 { fl = fl | LF_NONNEG }
                else if nv > 0 { fl = fl | LF_NONNEG | LF_POS | LF_NONZERO }
                else { fl = fl | LF_NONZERO }
            } else {
                if nv > 0 { fl = fl | LF_NONNEG | LF_POS | LF_NONZERO }
                else if nv == 0 { fl = fl | LF_NONNEG }
                else { fl = fl | LF_NONZERO }
                if var_ity == ITY_NONE && nv >= 0 && nv <= SAFE_IDX_MAX { fl = fl | LF_SAFE_IDX }
            }
            return fl
        }
        if vk == NK_CAST {
            let cfl = chk_req_expr_flags(val_e, 0)
            let city = chk_infer_req_ity(val_e, -1, 0)
            fl = fl | chk_adapt_flags_for_ity(cfl, city, var_ity)
        }
        return fl
    }
    if vk == NK_PATH {
        let sidx = loc_find_sym(g_n_sym0[val_e])
        if dbm_is_int_loc(sidx) {
            let sfl = g_loc_flags[sidx]
            let sity = g_loc_ity[sidx]
            if (sfl & LF_HAS_CONST) != 0 && chk_ity_val_fits(g_loc_const[sidx], sity, 0, var_ity) {
                let nv = chk_ity_narrow(g_loc_const[sidx], var_ity)
                g_chk_init_cval = nv
                fl = fl | LF_HAS_CONST
                if var_ity == ITY_U64 {
                    if nv == 0 { fl = fl | LF_NONNEG }
                    else if nv > 0 { fl = fl | LF_NONNEG | LF_POS | LF_NONZERO }
                    else { fl = fl | LF_NONZERO }
                } else {
                    if nv > 0 { fl = fl | LF_NONNEG | LF_POS | LF_NONZERO }
                    else if nv == 0 { fl = fl | LF_NONNEG }
                    else { fl = fl | LF_NONZERO }
                    if var_ity == ITY_NONE && nv >= 0 && nv <= SAFE_IDX_MAX { fl = fl | LF_SAFE_IDX }
                }
                return fl
            }
            fl = fl | chk_adapt_flags_for_ity(sfl & (LF_NONNEG | LF_POS | LF_NONZERO), sity, var_ity)
            if var_ity == ITY_NONE && sity == ITY_NONE && (sfl & LF_SAFE_IDX) != 0 {
                fl = fl | LF_SAFE_IDX
            }
        }
        return fl
    }
    if vk == NK_METHOD_CALL && g_n_sym0[val_e] == SYM_LEN && chk_is_builtin_len_call(val_e) {
        if var_ity == ITY_NONE { fl = fl | LF_NONNEG | LF_SAFE_IDX }
        else if var_ity == ITY_U64 { fl = fl | LF_NONNEG }
        return fl
    }
    fl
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
        var init_tnode: i64 = 0
        var init_tup: i64 = 0
        var init_ity: i64 = 0
        var init_prov: i64 = 0
        var init_arena: i64 = 0
        var init_is_ref_val: i64 = 0
        if init_e >= 0 {
            init_ty = check_expr(init_e, false)
            init_tn = g_chk_last_tn
            init_tnode = g_chk_last_tnode
            init_tup = g_chk_last_tup
            init_ity = g_chk_last_ity
            init_prov = g_chk_last_prov
            init_arena = g_chk_last_arena
            init_is_ref_val = g_chk_last_is_ref_val
        }

        let bsym: i64 = g_n_sym0[st_id]
        let is_ref: i64 = g_n_i2[st_id]
        let ty_node: i64 = g_n_i0[st_id]
        if ty_node >= 0 { check_type_node(ty_node) }
        var fl: i64 = 0
        if k == NK_STMT_VAR { fl = fl | LF_MUT }
        let decl_is_ref = is_ref != 0 || (ty_node >= 0 && g_n_kind[ty_node] == NK_TY_REF)
        if decl_is_ref { fl = fl | LF_REF }

        let decl_ty = chk_ty_from_type_node(ty_node)
        let decl_tnode = chk_tnode_from_type_node(ty_node)
        let decl_tup = chk_tup_from_type_node(ty_node)
        let decl_ity = chk_ity_from_type_node(ty_node)
        let decl_refine = chk_refine_from_type_node(ty_node)
        if ty_node >= 0 {
            chk_check_value_against_type(
                decl_ty, decl_tnode, decl_tup, decl_ity, ty_node,
                init_ty, init_tnode, init_tup, init_ity, init_e, st_id,
                "type mismatch: ", g_n_start[st_id], g_n_end[st_id]
            )
        }
        let final_ty = if decl_ty != TY_ANY { decl_ty } else { init_ty }
        var final_tn = chk_tname_from_type_node(ty_node)
        if final_tn == 0 { final_tn = init_tn }
        var final_tnode = if decl_tnode != TNODE_NONE { decl_tnode } else { init_tnode }
        let final_tup = if decl_tup > 0 { decl_tup } else { init_tup }
        let final_ity = if decl_ity != ITY_NONE { decl_ity } else { init_ity }

        var prov: i64 = 0
        var len_of: i64 = 0
        var cval: i64 = 0
        if init_e >= 0 {
            fl = chk_init_dbm_flags(init_e, final_ty, final_ity, fl)
            cval = g_chk_init_cval
            if final_ity != ITY_U64 && !chk_ity_is_narrow(final_ity) {
                len_of = expr_len_of_vec(init_e)
            }
            if decl_is_ref {
                check_active_borrows(init_e, k == NK_STMT_LET, g_n_start[st_id], g_n_end[st_id])
                prov = chk_arg_borrow_origin(init_e, init_prov)
            }
        }
        if final_tn == 0 && init_e >= 0 && g_n_kind[init_e] == NK_METHOD_CALL && chk_is_vec_init(init_e) {
            final_tn = SYM_VEC
            if final_tnode == TNODE_NONE { final_tnode = 0 - SYM_VEC - 100 }
        }
        if !decl_is_ref && init_e >= 0 &&
            (chk_is_noncopy_type(final_ty, final_tn, final_tnode, final_tup) || final_ty == TY_FN ||
             (final_ty == TY_ANY && init_prov != 0))
        {
            if init_prov != 0 {
                prov = init_prov
                fl = fl | LF_BORROWED
            } else if init_is_ref_val != 0 {
                fl = fl | LF_BORROWED
            } else if g_n_kind[init_e] == NK_PATH {
                let sidx = loc_find_sym(g_n_sym0[init_e])
                if sidx >= 0 && ((g_loc_flags[sidx] & LF_OWNED_VAL) != 0 || (g_loc_flags[sidx] & LF_TAKE_PARAM) != 0) {
                    if chk_is_droppable_type(g_loc_ty[sidx], g_loc_tname[sidx], g_loc_tnode[sidx]) ||
                        g_loc_ty[sidx] == TY_STR || g_loc_arena_src[sidx] > 0
                    {
                        // Aliasing a droppable/heap-str/arena local (`let t = s` without `take`) borrows `s`
                        prov = sidx + 1
                        fl = fl | LF_BORROWED
                    }
                }
            } else if g_n_kind[init_e] == NK_FIELD_ACCESS {
                let rsym = root_place_sym(init_e)
                let ridx = if rsym > 0 { loc_find_sym(rsym) } else { -1 }
                if ridx >= 0 && (g_loc_flags[ridx] & LF_OWNED_VAL) != 0 &&
                    chk_is_droppable_type(g_loc_ty[ridx], g_loc_tname[ridx], g_loc_tnode[ridx])
                {
                    prov = ridx + 1
                    fl = fl | LF_BORROWED
                }
            } else if !chk_expr_is_static_str(init_e) {
                fl = fl | LF_OWNED_VAL
            }
        }
        let pat_node: i64 = g_n_i3[st_id]
        if pat_node >= 0 && g_n_kind[pat_node] == NK_PAT_TUPLE {
            bind_tuple_pat_locals(pat_node, final_tup, k == NK_STMT_VAR)
        } else if bsym > 0 {
            loc_push_full(bsym, fl, prov, 0, len_of, cval, final_ty, final_tn, final_tnode, final_tup, final_ity, decl_refine)
            let lidx = g_loc_flags.len() - 1
            if init_arena > 0 { g_loc_arena_src[lidx] = init_arena }
            else if g_cur_arena_depth > 0 && chk_is_arena_alloc_type(final_ty, final_tn, final_tnode, final_tup) && init_e >= 0 && g_n_kind[init_e] != NK_PATH {
                g_loc_arena_src[lidx] = g_cur_arena_depth
            }
            if decl_refine >= 0 {
                apply_dbm_guard_subst(g_n_i1[decl_refine], g_n_sym0[decl_refine], bsym)
            }
            if final_tn == SYM_VEC {
                var ve_ty = chk_vec_elem_ty_from_type(ty_node)
                if ve_ty == TY_ANY { ve_ty = chk_vec_elem_ty_from_init(init_e) }
                g_loc_velem[lidx] = ve_ty
                if ve_ty != TY_ANY { g_chk_fn_has_velem = 1 }
                else if ty_node < 0 { g_loc_stmt_id[lidx] = st_id }
            }
            if (fl & LF_REF) != 0 && init_e >= 0 {
                var bprojs: i64 = 0
                let ik2: i64 = g_n_kind[init_e]
                if ik2 == NK_CALL || ik2 == NK_METHOD_CALL {
                    bprojs = prov_to_borrow_projs(prov)
                } else {
                    bprojs = collect_ref_borrow_projs(init_e)
                    if bprojs == 0 && prov != 0 { bprojs = prov_to_borrow_projs(prov) }
                }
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
        let nloc = g_loc_flags.len()
        let smark = g_snap_fl.len()
        var si: i64 = 0
        while si < nloc {
            g_snap_fl.push(g_loc_flags[si])
            g_snap_lt.push(g_loc_lt_len[si])
            g_snap_hr.push(g_loc_headroom[si])
            g_snap_lo.push(g_loc_len_of[si])
            g_snap_cv.push(g_loc_const[si])
            si += 1
        }
        apply_dbm_neg_guard(cond)
        let _ = check_expr(else_e, false)
        if expr_always_exits(else_e) {
            si = 0
            while si < nloc {
                let pi = smark + si
                g_loc_flags[si] = g_snap_fl[pi]
                g_loc_lt_len[si] = g_snap_lt[pi]
                g_loc_headroom[si] = g_snap_hr[pi]
                g_loc_len_of[si] = g_snap_lo[pi]
                g_loc_const[si] = g_snap_cv[pi]
                si += 1
            }
            apply_dbm_guard(cond)
        } else {
            // Non-diverging `check cond else { ... }` falls through: join DBM states!
            si = 0
            while si < nloc {
                let efl: i64 = g_loc_flags[si]
                let pfl: i64 = g_snap_fl[smark + si]
                var joined_dbm = (pfl & efl) & LF_DBM_MASK
                if (joined_dbm & LF_HAS_CONST) != 0 && g_snap_cv[smark + si] != g_loc_const[si] {
                    joined_dbm = joined_dbm & ~LF_HAS_CONST
                }
                g_loc_flags[si] = (pfl & ~LF_DBM_MASK) | ((pfl | efl) & LF_MOVED) | joined_dbm
                if !dbm_id_eq(g_snap_lt[smark + si], g_loc_lt_len[si]) {
                    g_loc_lt_len[si] = 0
                    g_loc_headroom[si] = 0
                } else if g_snap_hr[smark + si] < g_loc_headroom[si] {
                    g_loc_headroom[si] = g_snap_hr[smark + si]
                }
                if !dbm_id_eq(g_snap_lo[smark + si], g_loc_len_of[si]) { g_loc_len_of[si] = 0 }
                si += 1
            }
        }
        g_snap_fl.set_len(smark)
        g_snap_lt.set_len(smark)
        g_snap_hr.set_len(smark)
        g_snap_lo.set_len(smark)
        g_snap_cv.set_len(smark)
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
    if g_chk_checking_tail == 0 && g_chk_in_ret_pos == 0 { return check_expr_inner(e, discarded) }
    let k: i64 = if e >= 0 { g_n_kind[e] } else { 0 }
    if k == NK_BLOCK || k == NK_IF || k == NK_MATCH {
        return check_expr_inner(e, discarded)
    }
    let was_tail = g_chk_checking_tail
    let was_ret = g_chk_in_ret_pos
    g_chk_checking_tail = 0
    g_chk_in_ret_pos = 0
    let ty = check_expr_inner(e, discarded)
    if e >= 0 && k != NK_RETURN && k != NK_THROW && k != NK_BECOME && k != NK_BREAK && k != NK_CONTINUE {
        if was_ret != 0 && g_cur_fn_ret_is_ref != 0 {
            g_chk_last_prov = chk_arg_borrow_origin(e, g_chk_last_prov)
            if g_cur_fn_ret_is_mut_ref != 0 && g_chk_last_is_mut == 0 {
                let rs = root_place_sym(e)
                let ridx = if rs > 0 { loc_find_sym(rs) } else { -1 }
                if ridx >= 0 && (g_loc_flags[ridx] & LF_MUT) == 0 {
                    diag_error(
                        "cannot_mutate_ref",
                        str.concat("cannot return immutable binding `", str.concat(sym_str(rs), "` as `ref mut`")),
                        g_n_start[e], g_n_end[e],
                        "declare the source `mut` or return an immutable `ref`"
                    )
                    g_chk_last_is_mut = 1
                }
            }
        }
        if was_tail != 0 {
            if g_cur_fn_ret_refine >= 0 {
                chk_check_refinement(g_cur_fn_ret_refine, e, g_cur_fn_node, "return value: ")
            }
            if g_cur_fn_has_ens != 0 {
                chk_check_fn_ensures(e, g_n_start[e], g_n_end[e])
            }
        }
    }
    ty
}

fn check_expr_inner(e: i64, discarded: bool) -> i64 {
    g_chk_last_tn = 0
    g_chk_last_tnode = 0
    g_chk_last_tup = 0
    g_chk_last_ity = 0
    g_chk_last_field_ty = -1
    g_chk_last_prov = 0
    g_chk_last_arena = 0
    g_chk_last_is_ref_val = 0
    g_chk_last_is_mut = 0
    if e < 0 { return TY_ANY }
    let k: i64 = g_n_kind[e]

    // Fast literal returns (no recursion, no allocations!)
    if k == NK_LIT_INT {
        let sf: i64 = g_n_sym1[e]
        if sf > 0 {
            let sity = chk_ity_from_sym(sf)
            if sity != ITY_NONE {
                chk_check_int_lit_range_ity(sity, e, g_n_start[e], g_n_end[e])
                g_chk_last_ity = sity
            }
        }
        return TY_INT
    }
    if k == NK_LIT_CHAR || k == NK_LIT_BYTE { return TY_INT }
    if k == NK_LIT_STR || k == NK_LIT_CSTR { return TY_STR }
    if k == NK_LIT_BOOL { return TY_BOOL }
    if k == NK_LIT_FLOAT { return TY_FLOAT }
    if k == NK_LIT_BSTR {
        g_chk_last_tn = SYM_BYTES
        g_chk_last_tnode = 0 - SYM_BYTES - 100
        return TY_NAMED
    }

    if k == NK_PATH {
        let nsym: i64 = g_n_sym0[e]
        let idx = loc_find_sym(nsym)
        if idx >= 0 {
            let fl: i64 = g_loc_flags[idx]
            if (fl & LF_MOVED) != 0 {
                diag_error("use_after_move", str.concat("use of moved value `", str.concat(sym_str(nsym), "`")), g_n_start[e], g_n_end[e], "")
            }
            let lty: i64 = g_loc_ty[idx]
            let ltn: i64 = g_loc_tname[idx]
            let ltnode: i64 = g_loc_tnode[idx]
            let ltup: i64 = g_loc_tup[idx]
            g_chk_last_tn = ltn
            g_chk_last_tnode = ltnode
            g_chk_last_tup = ltup
            g_chk_last_ity = g_loc_ity[idx]
            g_chk_last_arena = g_loc_arena_src[idx]
            g_chk_last_is_mut = if (fl & LF_MUT) != 0 { 1 } else { 0 }
            if (fl & LF_REF) != 0 {
                g_chk_last_is_ref_val = 1
                g_chk_last_prov = if g_loc_prov[idx] != 0 { g_loc_prov[idx] } else { idx + 1 }
            } else if g_loc_prov[idx] != 0 {
                g_chk_last_prov = g_loc_prov[idx]
                if (fl & LF_BORROWED) != 0 { g_chk_last_is_ref_val = 1 }
            } else if (fl & LF_PARAM) != 0 && (fl & LF_TAKE_PARAM) == 0 && chk_is_noncopy_type(lty, ltn, ltnode, ltup) {
                g_chk_last_prov = idx + 1
            }
            return lty
        }
        let sym = mod_resolve_local_sym(g_cur_mod, nsym)
        if sym >= 0 {
            let sk: i64 = g_n_kind[sym]
            if sk == NK_FN {
                if (g_n_i0[sym] & FN_HAS_REQ) != 0 { g_req_unproved_fns.insert(sym) }
                chk_mark_fn_refines_unproved(sym)
                return TY_FN
            }
            if sk == NK_CONST || sk == NK_STATIC {
                let gk = (g_res_mod << 32) | (g_res_sym & 0xFFFFFFFF)
                let gty = g_global_ty.get_or(gk, TY_ANY)
                let gtn = g_global_tn.get_or(gk, 0)
                let gtnode = g_global_tnode.get_or(gk, 0)
                g_chk_last_tn = gtn
                g_chk_last_tnode = gtnode
                g_chk_last_tup = g_global_tup.get_or(gk, 0)
                g_chk_last_ity = g_global_ity.get_or(gk, 0)
                if sk == NK_STATIC && chk_is_droppable_type(gty, gtn, gtnode) {
                    g_chk_last_prov = PROV_STATIC_OWN
                }
                if sk == NK_STATIC && g_n_i2[sym] != 0 { g_chk_last_is_mut = 1 }
                return gty
            }
            return TY_ANY
        }
        if mod_resolve_alias_sym(g_cur_mod, nsym) >= 0 { return TY_ANY }
        let var_en = mod_resolve_variant_sym(g_cur_mod, nsym)
        if var_en >= 0 {
            if !chk_is_var_ambig(g_cur_mod, nsym) {
                g_chk_last_tn = g_n_sym0[var_en]
                g_chk_last_tnode = var_en + 1
                return TY_NAMED
            }
            return TY_ANY
        }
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
        let ltnode = g_chk_last_tnode
        let ltup = g_chk_last_tup
        let lity = g_chk_last_ity
        let lprov = g_chk_last_prov
        let larena = g_chk_last_arena
        var rt: i64 = TY_ANY
        var rtn: i64 = 0
        var rity: i64 = 0
        var rprov: i64 = 0
        var rarena: i64 = 0
        if op == BOP_AND || op == BOP_OR {
            let nloc = g_loc_flags.len()
            let smark = g_snap_fl.len()
            var si: i64 = 0
            while si < nloc {
                g_snap_fl.push(g_loc_flags[si])
                g_snap_lt.push(g_loc_lt_len[si])
                g_snap_hr.push(g_loc_headroom[si])
                g_snap_lo.push(g_loc_len_of[si])
                g_snap_cv.push(g_loc_const[si])
                si += 1
            }
            if op == BOP_AND {
                apply_dbm_guard(lhs)
                bind_condition_locals(lhs)
            } else {
                apply_dbm_neg_guard(lhs)
            }
            rt = check_expr(rhs, false)
            rtn = g_chk_last_tn
            rity = g_chk_last_ity
            rprov = g_chk_last_prov
            rarena = g_chk_last_arena
            loc_truncate(nloc)
            // Sound join: rhs may or may not execute, so intersect pre-rhs and post-rhs DBM facts!
            si = 0
            while si < nloc {
                let sidx = smark + si
                let pfl: i64 = g_snap_fl[sidx]
                let rfl: i64 = g_loc_flags[si]
                var joined_dbm = (pfl & rfl) & LF_DBM_MASK
                if (joined_dbm & LF_HAS_CONST) != 0 && g_snap_cv[sidx] != g_loc_const[si] {
                    joined_dbm = joined_dbm & ~LF_HAS_CONST
                }
                g_loc_flags[si] = (pfl & ~LF_DBM_MASK) | ((pfl | rfl) & LF_MOVED) | joined_dbm
                g_loc_const[si] = g_snap_cv[sidx]
                if !dbm_id_eq(g_snap_lt[sidx], g_loc_lt_len[si]) {
                    g_loc_lt_len[si] = 0
                    g_loc_headroom[si] = 0
                } else if g_snap_hr[sidx] < g_loc_headroom[si] {
                    g_loc_headroom[si] = g_snap_hr[sidx]
                }
                if !dbm_id_eq(g_snap_lo[sidx], g_loc_len_of[si]) { g_loc_len_of[si] = 0 }
                si += 1
            }
            g_snap_fl.set_len(smark)
            g_snap_lt.set_len(smark)
            g_snap_hr.set_len(smark)
            g_snap_lo.set_len(smark)
            g_snap_cv.set_len(smark)
        } else {
            rt = check_expr(rhs, false)
            rtn = g_chk_last_tn
            rity = g_chk_last_ity
            rprov = g_chk_last_prov
            rarena = g_chk_last_arena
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
            g_chk_last_tnode = ltnode
            g_chk_last_tup = ltup
            g_chk_last_ity = 0
            g_chk_last_prov = prov_union(lprov, rprov)
            g_chk_last_arena = if larena > rarena { larena } else { rarena }
            g_chk_last_is_ref_val = 0
            g_chk_last_is_mut = 0
            return lt
        }
        if op >= BOP_EQ && op <= BOP_OR {
            g_chk_last_tn = 0
            g_chk_last_tnode = 0
            g_chk_last_tup = 0
            g_chk_last_ity = 0
            g_chk_last_prov = 0
            g_chk_last_arena = 0
            g_chk_last_is_ref_val = 0
            g_chk_last_is_mut = 0
            return TY_BOOL
        }
        g_chk_last_tn = if (sym_flags(ltn) & SYMF_SIMD) != 0 { ltn } else { rtn }
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = if lity != ITY_NONE && lity == rity { lity } else { ITY_NONE }
        g_chk_last_prov = 0
        g_chk_last_arena = 0
        g_chk_last_is_ref_val = 0
        g_chk_last_is_mut = 0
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
        let b_tn = g_chk_last_tn
        let b_prov = g_chk_last_prov
        let b_arena = g_chk_last_arena
        let b_is_mut = g_chk_last_is_mut
        let _ = check_expr(idx_e, false)
        try_prove_index(e, base, idx_e)
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        g_chk_last_is_ref_val = 0
        g_chk_last_is_mut = b_is_mut
        // StrVec / Dict indexing allocates a fresh owned `str` copy
        if b_tn == SYM_STRVEC || (b_tn > 0 && str.eq(sym_str(b_tn), "Dict")) {
            g_chk_last_prov = 0
            g_chk_last_arena = 0
            return TY_STR
        }
        g_chk_last_prov = b_prov
        g_chk_last_arena = b_arena
        if g_chk_fn_has_velem != 0 && base >= 0 && g_n_kind[base] == NK_PATH {
            let bi = loc_find_sym(g_n_sym0[base])
            if bi >= 0 && g_loc_velem[bi] != TY_ANY {
                if g_loc_velem[bi] == TY_INT || g_loc_velem[bi] == TY_FLOAT || g_loc_velem[bi] == TY_BOOL {
                    g_chk_last_prov = 0
                    g_chk_last_arena = 0
                }
                return g_loc_velem[bi]
            }
        }
        return TY_ANY
    }

    if k == NK_ASSIGN {
        let target: i64 = g_n_i1[e]
        let val: i64 = g_n_i2[e]
        let aop: i64 = g_n_i0[e]
        let vt = check_expr(val, false)
        let vtn = g_chk_last_tn
        let vtnode = g_chk_last_tnode
        let vtup = g_chk_last_tup
        let vity = g_chk_last_ity
        let vprov = g_chk_last_prov
        let varena = g_chk_last_arena
        check_place_mutable(target, g_n_start[target], g_n_end[target])
        check_active_borrows(target, false, g_n_start[target], g_n_end[target])
        if aop == AOP_ASSIGN && g_cur_fn_is_generic_tmpl == 0 {
            let trs = root_place_sym(target)
            let tidx = if trs > 0 { loc_find_sym(trs) } else { -1 }
            let val_is_arena = varena > 0 || (g_cur_arena_depth > 0 && chk_is_arena_alloc_type(vt, vtn, vtnode, vtup))
            let val_is_nc = chk_is_noncopy_type(vt, vtn, vtnode, vtup) || vt == TY_FN
            if tidx < 0 && trs > 0 {
                // Target is a `static mut` global!
                if val_is_arena {
                    diag_error("arena_escape", "cannot store arena-allocated value into `static mut`", g_n_start[e], g_n_end[e], "allocate outside `with Arena.new()`")
                } else if val_is_nc && vprov != 0 && vprov != PROV_STATIC_REF &&
                    !(vprov == PROV_STATIC_OWN && !chk_is_droppable_type(vt, vtn, vtnode))
                {
                    diag_error("borrowed_value_escape", "cannot store borrowed value into `static mut`", g_n_start[e], g_n_end[e], "pass ownership with `take` or clone/construct a fresh value")
                }
            } else if tidx >= 0 {
                let tfl: i64 = g_loc_flags[tidx]
                // Outer arena escape check
                if val_is_arena && g_arena_loc_marks.len() > 0 {
                    let top_amark: i64 = g_arena_loc_marks[g_arena_loc_marks.len() - 1]
                    if tidx < top_amark {
                        diag_error("arena_escape", str.concat("cannot store arena-allocated value into outer variable `", str.concat(sym_str(trs), "`")), g_n_start[e], g_n_end[e], "keep arena-allocated values within `with Arena.new()`")
                    }
                }
                if (tfl & LF_PARAM) != 0 && (tfl & LF_TAKE_PARAM) == 0 && (tfl & LF_MUT) != 0 {
                    // Assigning into a `mut` parameter (`out = val` or `out.field = val`)!
                    if val_is_nc && vprov != 0 {
                        let bad_o = chk_prov_has_non_self_origin(vprov, tidx)
                        if bad_o > 0 {
                            let is_local_o = bad_o == PROV_TEMP || bad_o == PROV_ESCAPED_LOC ||
                                (bad_o <= PROV_SLOT_MAX && (g_loc_flags[bad_o - 1] & LF_PARAM) == 0)
                            let is_drop_val = chk_is_droppable_type(vt, vtn, vtnode) ||
                                (bad_o <= PROV_SLOT_MAX && chk_is_droppable_type(g_loc_ty[bad_o - 1], g_loc_tname[bad_o - 1], g_loc_tnode[bad_o - 1]))
                            if is_local_o || (target >= 0 && g_n_kind[target] == NK_PATH) || is_drop_val || vt != TY_STR {
                                diag_error(
                                    "borrowed_value_escape",
                                    str.concat("cannot store borrowed value `", str.concat(chk_origin_label(bad_o), str.concat("` into `mut` parameter `", str.concat(sym_str(trs), "`")))),
                                    g_n_start[e], g_n_end[e],
                                    "take ownership with `take` or clone/construct a fresh value"
                                )
                            }
                        }
                    } else if val_is_nc && val >= 0 && g_n_kind[val] == NK_PATH {
                        let vidx = loc_find_sym(g_n_sym0[val])
                        if vidx >= 0 && (g_loc_flags[vidx] & LF_OWNED_VAL) != 0 && chk_is_droppable_type(g_loc_ty[vidx], g_loc_tname[vidx], g_loc_tnode[vidx]) {
                            diag_error(
                                "borrowed_value_escape",
                                str.concat("cannot store local owned value `", str.concat(sym_str(g_n_sym0[val]), str.concat("` into `mut` parameter `", str.concat(sym_str(trs), "` without `take`")))),
                                g_n_start[e], g_n_end[e],
                                str.concat("transfer ownership explicitly with `take ", str.concat(sym_str(g_n_sym0[val]), "`"))
                            )
                        }
                    }
                } else if val_is_nc {
                    // Assigning into a local `var`: check inner-block borrow escape & propagate provenance!
                    let bad_inner = chk_prov_has_local_at_or_above(vprov, g_loc_blk_depth[tidx] + 1)
                    if bad_inner > 0 {
                        diag_error(
                            "dangling_ref_escape",
                            str.concat("cannot store value borrowing inner local `", str.concat(chk_origin_label(bad_inner), str.concat("` into outer variable `", str.concat(sym_str(trs), "`")))),
                            g_n_start[e], g_n_end[e],
                            "declare the value in the outer scope or clone it"
                        )
                    } else if vprov != 0 {
                        g_loc_prov[tidx] = prov_union(g_loc_prov[tidx], vprov)
                        g_loc_flags[tidx] = g_loc_flags[tidx] | LF_BORROWED
                    }
                    if val_is_arena && g_loc_arena_src[tidx] < g_cur_arena_depth {
                        g_loc_arena_src[tidx] = if varena > 0 { varena } else { g_cur_arena_depth }
                    }
                }
            }
        }
        if target >= 0 && g_n_kind[target] == NK_PATH {
            let vsym: i64 = g_n_sym0[target]
            let idx = loc_find_sym(vsym)
            if idx >= 0 {
                let tt: i64 = g_loc_ty[idx]
                let tref: i64 = g_loc_refine[idx]
                if aop == AOP_ADD && vt != TY_ANY && tt != TY_ANY && (tt == TY_STR) != (vt == TY_STR) {
                    diag_error("type_mismatch", "string addition requires two string operands", g_n_start[e], g_n_end[e], "")
                }
                if aop == AOP_ASSIGN {
                    chk_check_value_lazy(
                        tt, g_loc_tnode[idx], g_loc_tup[idx], g_loc_ity[idx], tref,
                        vt, vtnode, vtup, vity, val, e,
                        CHK_CTX_ASSIGN, vsym, 0,
                        g_n_start[e], g_n_end[e]
                    )
                    var fl: i64 = g_loc_flags[idx] & ~(LF_MOVED | LF_DBM_MASK)
                    if vprov == 0 && (fl & LF_REF) == 0 {
                        g_loc_prov[idx] = 0
                        fl = fl & ~LF_BORROWED
                    }
                    let tgt_ity: i64 = g_loc_ity[idx]
                    fl = chk_init_dbm_flags(val, tt, tgt_ity, fl)
                    g_loc_const[idx] = g_chk_init_cval
                    g_loc_flags[idx] = fl
                    g_loc_lt_len[idx] = 0
                    g_loc_headroom[idx] = 0
                    g_loc_len_of[idx] = if tgt_ity != ITY_U64 && !chk_ity_is_narrow(tgt_ity) { expr_len_of_vec(val) } else { 0 }
                    dbm_invalidate_vec_len(vsym)
                    if tref >= 0 {
                        apply_dbm_guard_subst(g_n_i1[tref], g_n_sym0[tref], vsym)
                    }
                } else if aop == AOP_ADD {
                    let tgt_ity: i64 = g_loc_ity[idx]
                    let is_small_step = val >= 0 && g_n_kind[val] == NK_LIT_INT &&
                        g_n_i0[val] >= 0 && g_n_i0[val] <= SAFE_STEP_MAX
                    var fl: i64 = g_loc_flags[idx] & ~(LF_NONZERO | LF_POS | LF_HAS_CONST)
                    if tgt_ity == ITY_NONE {
                        if !is_small_step || ((g_loc_flags[idx] & LF_SAFE_IDX) == 0 && g_loc_lt_len[idx] == 0 && g_loc_len_of[idx] == 0) {
                            fl = fl & ~(LF_NONNEG | LF_SAFE_IDX)
                        }
                    } else if tgt_ity == ITY_U8 || tgt_ity == ITY_U16 || tgt_ity == ITY_U32 {
                        fl = (fl & ~LF_SAFE_IDX) | LF_NONNEG
                    } else {
                        fl = fl & ~(LF_NONNEG | LF_SAFE_IDX)
                    }
                    g_loc_flags[idx] = fl
                    g_loc_lt_len[idx] = 0
                    g_loc_headroom[idx] = 0
                    g_loc_len_of[idx] = 0
                    if tref >= 0 {
                        g_refine_unproved.insert(tref)
                        g_refine_unproved.insert(e)
                    }
                } else {
                    g_loc_flags[idx] = g_loc_flags[idx] & ~LF_DBM_MASK
                    g_loc_lt_len[idx] = 0
                    g_loc_headroom[idx] = 0
                    g_loc_len_of[idx] = 0
                    if tref >= 0 {
                        g_refine_unproved.insert(tref)
                        g_refine_unproved.insert(e)
                    }
                }
                dbm_invalidate_borrowed_targets(idx)
            } else {
                let gsym = mod_resolve_local_sym(g_cur_mod, vsym)
                if gsym >= 0 && (g_n_kind[gsym] == NK_STATIC || g_n_kind[gsym] == NK_CONST) {
                    let gk = (g_res_mod << 32) | (g_res_sym & 0xFFFFFFFF)
                    let gty = g_global_ty.get_or(gk, TY_ANY)
                    if aop == AOP_ADD && vt != TY_ANY && gty != TY_ANY && (gty == TY_STR) != (vt == TY_STR) {
                        diag_error("type_mismatch", "string addition requires two string operands", g_n_start[e], g_n_end[e], "")
                    } else if aop == AOP_ASSIGN {
                        let is_zero_handle = gty == TY_NAMED && g_n_kind[val] == NK_LIT_INT && g_n_i0[val] == 0
                        if !is_zero_handle {
                            chk_check_value_lazy(
                                gty, g_global_tnode.get_or(gk, 0), g_global_tup.get_or(gk, 0),
                                g_global_ity.get_or(gk, 0), g_n_i0[gsym],
                                vt, vtnode, vtup, vity, val, e,
                                CHK_CTX_ASSIGN, vsym, 0,
                                g_n_start[e], g_n_end[e]
                            )
                        }
                    }
                } else if aop == AOP_ADD && vt != TY_ANY {
                    let tt = chk_infer_expr_ty(target)
                    if tt != TY_ANY && (tt == TY_STR) != (vt == TY_STR) {
                        diag_error("type_mismatch", "string addition requires two string operands", g_n_start[e], g_n_end[e], "")
                    }
                }
            }
        } else {
            let tt = check_expr(target, false)
            let ttnode = g_chk_last_tnode
            let ttup = g_chk_last_tup
            let tity = g_chk_last_ity
            let tfty = g_chk_last_field_ty
            if aop == AOP_ADD && vt != TY_ANY && tt != TY_ANY && (tt == TY_STR) != (vt == TY_STR) {
                diag_error("type_mismatch", "string addition requires two string operands", g_n_start[e], g_n_end[e], "")
            }
            if target >= 0 && g_n_kind[target] == NK_FIELD_ACCESS && aop == AOP_ASSIGN {
                chk_check_value_lazy(
                    tt, ttnode, ttup, tity, tfty,
                    vt, vtnode, vtup, vity, val, e,
                    CHK_CTX_FIELD_ASSIGN, g_n_sym0[target], 0,
                    g_n_start[e], g_n_end[e]
                )
            }
        }
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        return TY_ANY
    }

    if k == NK_CALL {
        let callee: i64 = g_n_i0[e]
        let nargs = ast_clen(e)
        var fn_node: i64 = -1
        var var_en_node: i64 = -1
        var csym: i64 = 0
        var is_known_callable = false
        if callee >= 0 && g_n_kind[callee] == NK_PATH {
            csym = g_n_sym0[callee]
            if csym == SYM_SIZEOF || csym == SYM_ALIGNOF {
                if nargs >= 1 {
                    let a0: i64 = g_n_i0[ast_child(e, 0)]
                    if a0 >= 0 && g_n_kind[a0] == NK_PATH && (sym_flags(g_n_sym0[a0]) & (SYMF_PRIM_ANY | SYMF_SIMD)) != 0 {
                        g_chk_last_tn = 0
                        g_chk_last_tnode = 0
                        g_chk_last_tup = 0
                        return TY_INT
                    }
                    let _ = check_expr(a0, false)
                }
                g_chk_last_tn = 0
                g_chk_last_tnode = 0
                g_chk_last_tup = 0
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
                } else {
                    let ven = mod_resolve_variant_sym(g_cur_mod, csym)
                    if ven >= 0 {
                        is_known_callable = true
                        if !chk_is_var_ambig(g_cur_mod, csym) { var_en_node = ven }
                    }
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

        if var_en_node >= 0 {
            let vnode = chk_find_enum_variant(var_en_node, csym)
            if vnode >= 0 {
                chk_check_variant_call(var_en_node, vnode, e, sym_str(csym))
                g_chk_last_tn = g_n_sym0[var_en_node]
                g_chk_last_tnode = var_en_node + 1
                g_chk_last_tup = 0
                g_chk_last_ity = 0
                return TY_NAMED
            }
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
        let aprov_mark: i64 = g_call_arg_provs.len()
        var args_may_mutate = false
        var fcl_cached: i64 = if fn_node >= 0 { ast_clen(fn_node) } else { 0 }
        var p_cursor: i64 = 0
        var p_idx: i64 = 0
        var i: i64 = 0
        while i < nargs {
            let arg = ast_child(e, i)
            let aval: i64 = g_n_i0[arg]
            var amode: i64 = g_n_i1[arg]
            var param_node: i64 = -1
            var param_ty_node: i64 = -1
            if fn_node >= 0 {
                while p_cursor < fcl_cached {
                    let ch = ast_child(fn_node, p_cursor)
                    p_cursor += 1
                    if g_n_kind[ch] == NK_PARAM {
                        if p_idx == i {
                            let pm: i64 = g_n_i0[ch]
                            if pm != PM_READ { amode = pm }
                            param_node = ch
                            param_ty_node = g_n_i1[ch]
                            p_idx += 1
                            break
                        }
                        p_idx += 1
                    }
                }
            }
            if fn_node >= 0 && (g_n_i0[fn_node] & FN_HAS_REQ) != 0 && !args_may_mutate && chk_expr_may_mutate(aval) {
                args_may_mutate = true
            }
            let aty = check_expr(aval, false)
            let atnode = g_chk_last_tnode
            let atup = g_chk_last_tup
            let aity = g_chk_last_ity
            g_call_arg_provs.push(g_chk_last_prov)
            g_call_arg_arenas.push(g_chk_last_arena)
            if param_ty_node >= 0 {
                let ptk: i64 = g_n_kind[param_ty_node]
                let pty_c = chk_ty_from_type_node(param_ty_node)
                let p_may_alias = g_chk_has_alias != 0 && ptk == NK_TY_PATH && (sym_flags(g_n_sym1[param_ty_node]) & SYMF_PRIM_ANY) == 0
                if !(!p_may_alias && ptk == NK_TY_PATH && pty_c == aty && pty_c != TY_NAMED && (pty_c != TY_INT || chk_ity_from_sym(g_n_sym1[param_ty_node]) == ITY_NONE)) {
                    chk_check_value_lazy(
                        pty_c,
                        chk_tnode_from_type_node(param_ty_node),
                        chk_tup_from_type_node(param_ty_node),
                        chk_ity_from_type_node(param_ty_node),
                        param_ty_node,
                        aty, atnode, atup, aity, aval, param_node,
                        CHK_CTX_ARG, csym, 0,
                        g_n_start[aval], g_n_end[aval]
                    )
                }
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
                check_take_source(aval, g_n_start[aval], g_n_end[aval])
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
                if args_may_mutate {
                    g_req_called_fns.insert(fn_node)
                    g_req_unproved_fns.insert(fn_node)
                } else {
                    check_call_preconds(fn_node, e, -1, sym_str(csym))
                }
            }
            let rty_n: i64 = g_n_i1[fn_node]
            let rprov = chk_call_subst_ret_prov(fn_node, e, -1, 0, aprov_mark, nargs)
            g_call_arg_provs.set_len(aprov_mark)
            g_call_arg_arenas.set_len(aprov_mark)
            let res_ty = chk_ty_from_type_node(rty_n)
            let res_tn = chk_tname_from_type_node(rty_n)
            let res_tnode = chk_tnode_from_type_node(rty_n)
            let res_tup = chk_tup_from_type_node(rty_n)
            g_chk_last_tn = res_tn
            g_chk_last_tnode = res_tnode
            g_chk_last_tup = res_tup
            g_chk_last_ity = chk_ity_from_type_node(rty_n)
            g_chk_last_prov = rprov
            g_chk_last_is_ref_val = if rty_n >= 0 && g_n_kind[rty_n] == NK_TY_REF { 1 } else { 0 }
            g_chk_last_is_mut = if rty_n >= 0 && g_n_kind[rty_n] == NK_TY_REF && g_n_i0[rty_n] != 0 { 1 } else { 0 }
            g_chk_last_arena = if g_cur_arena_depth > 0 && chk_is_arena_alloc_type(res_ty, res_tn, res_tnode, res_tup) { g_cur_arena_depth } else { 0 }
            return res_ty
        }
        g_call_arg_provs.set_len(aprov_mark)
        g_call_arg_arenas.set_len(aprov_mark)
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        g_chk_last_prov = 0
        g_chk_last_arena = 0
        g_chk_last_is_ref_val = 0
        g_chk_last_is_mut = 0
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
        let r_tnode = g_chk_last_tnode
        let r_prov = g_chk_last_prov
        let r_arena = g_chk_last_arena
        let r_is_ref = g_chk_last_is_ref_val
        let r_is_mut = g_chk_last_is_mut
        var mod_fn_node: i64 = -1
        var static_impl_fn: i64 = -1
        var is_mod_call = false
        var recv_is_path = recv >= 0 && g_n_kind[recv] == NK_PATH
        var recv_sym: i64 = if recv_is_path { g_n_sym0[recv] } else { 0 }

        // Enum variant payload construction: `E.Int(...)` or `mod.E.Int(...)`
        if recv_is_path && loc_find_sym(recv_sym) < 0 {
            let en = chk_resolve_enum_node(recv_sym)
            if en >= 0 {
                let vnode = chk_find_enum_variant(en, msym)
                if vnode >= 0 {
                    chk_check_variant_call(en, vnode, e, str.concat(sym_str(recv_sym), str.concat(".", sym_str(msym))))
                    g_chk_last_tn = g_n_sym0[en]
                    g_chk_last_tnode = en + 1
                    g_chk_last_tup = 0
                    g_chk_last_ity = 0
                    return TY_NAMED
                }
                if chk_impl_method_by_tnode(en + 1, msym) < 0 {
                    diag_error(
                        "unknown_variant",
                        str.concat("enum `", str.concat(sym_str(recv_sym), str.concat("` has no variant `", str.concat(sym_str(msym), "`")))),
                        g_n_start[e], g_n_end[e], ""
                    )
                    g_chk_last_tn = g_n_sym0[en]
                    g_chk_last_tnode = en + 1
                    g_chk_last_tup = 0
                    g_chk_last_ity = 0
                    return TY_NAMED
                }
            }
        } else if recv >= 0 && g_n_kind[recv] == NK_FIELD_ACCESS {
            let rbase: i64 = g_n_i0[recv]
            if rbase >= 0 && g_n_kind[rbase] == NK_PATH && loc_find_sym(g_n_sym0[rbase]) < 0 {
                let tmod = mod_resolve_alias_sym(g_cur_mod, g_n_sym0[rbase])
                if tmod >= 0 {
                    let mem = mod_resolve_member_sym(tmod, g_n_sym0[recv])
                    if mem >= 0 && g_n_kind[mem] == NK_ENUM {
                        let vnode = chk_find_enum_variant(mem, msym)
                        if vnode >= 0 {
                            chk_check_variant_call(mem, vnode, e, str.concat(sym_str(g_n_sym0[mem]), str.concat(".", sym_str(msym))))
                            g_chk_last_tn = g_n_sym0[mem]
                            g_chk_last_tnode = mem + 1
                            g_chk_last_tup = 0
                            g_chk_last_ity = 0
                            return TY_NAMED
                        }
                        if chk_impl_method_by_tnode(mem + 1, msym) < 0 {
                            diag_error(
                                "unknown_variant",
                                str.concat("enum `", str.concat(sym_str(g_n_sym0[mem]), str.concat("` has no variant `", str.concat(sym_str(msym), "`")))),
                                g_n_start[e], g_n_end[e], ""
                            )
                            g_chk_last_tn = g_n_sym0[mem]
                            g_chk_last_tnode = mem + 1
                            g_chk_last_tup = 0
                            g_chk_last_ity = 0
                            return TY_NAMED
                        }
                    }
                    if mem >= 0 && (g_n_kind[mem] == NK_STRUCT || g_n_kind[mem] == NK_ENUM) {
                        static_impl_fn = chk_impl_method_by_tnode(mem + 1, msym)
                    }
                }
            }
        }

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
                let sd = chk_resolve_struct_node(recv_sym)
                let ed = if sd < 0 { chk_resolve_enum_node(recv_sym) } else { sd }
                if ed >= 0 {
                    static_impl_fn = chk_impl_method_by_tnode(ed + 1, msym)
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
        var is_user_take_self = false
        var declared_read = false
        var is_ui_handle = false
        var ui_method: i64 = -1
        var impl_fn_node: i64 = -1
        if !is_mod_call && (r_tn > 0 || r_tnode >= 1) {
            is_ui_handle = r_tn > 0 && (sym_flags(r_tn) & SYMF_UI_HANDLE) != 0
            var imf: i64 = -1
            if r_tnode >= 1 { imf = chk_impl_method_by_tnode(r_tnode, msym) }
            if imf < 0 && r_tn > 0 { imf = chk_impl_method(r_tn, msym) }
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
                    is_user_take_self = g_n_i0[p0] == PM_TAKE
                    declared_read = g_n_i0[p0] == PM_READ
                }
            }
        }
        let mfl = sym_flags(msym)
        let is_readonly_overload = declared_read || (msym == SYM_KEY && nargs == 0) ||
            (msym == SYM_TEXT && nargs == 0) || (msym == SYM_CLEAR && nargs == 1)
        if is_user_take_self {
            check_take_source(recv, g_n_start[recv], g_n_end[recv])
            check_active_borrows(recv, false, g_n_start[recv], g_n_end[recv])
            dbm_invalidate_var(root_place_sym(recv))
            mark_moved(recv, g_n_start[recv], g_n_end[recv])
        } else if !is_mod_call && !is_ui_handle && !is_readonly_overload && recv_ty != TY_SIMD &&
            ((mfl & SYMF_MUTATING_MTH) != 0 || is_user_mut_self)
        {
            if r_is_ref != 0 && r_is_mut == 0 {
                diag_error(
                    "cannot_mutate_ref",
                    str.concat("cannot call mutating method `", str.concat(sym_str(msym), "` on immutable reference")),
                    g_n_start[recv], g_n_end[recv],
                    "return or bind a `ref mut` instead"
                )
            } else {
                check_place_mutable(recv, g_n_start[recv], g_n_end[recv])
            }
            check_active_borrows(recv, false, g_n_start[recv], g_n_end[recv])
            let rroot = root_place_sym(recv)
            if (mfl & SYMF_SHRINKING_MTH) != 0 || is_user_mut_self {
                dbm_invalidate_vec_len(rroot)
            } else {
                dbm_invalidate_vec_len_eq(rroot)
            }
        }
        var chk_fn_node: i64 = mod_fn_node
        var chk_fn_skip_self: i64 = 0
        if chk_fn_node < 0 && static_impl_fn >= 0 && g_n_i2[static_impl_fn] >= 0 {
            chk_fn_node = static_impl_fn
        } else if chk_fn_node < 0 && impl_fn_node >= 0 && g_n_i2[impl_fn_node] >= 0 && !is_ui_handle && r_tnode >= 1 {
            chk_fn_node = impl_fn_node
            if ast_clen(impl_fn_node) > 0 {
                let p0 = ast_child(impl_fn_node, 0)
                if g_n_kind[p0] == NK_PARAM && g_n_i2[p0] != 0 { chk_fn_skip_self = 1 }
            }
        }
        var mfcl: i64 = if chk_fn_node >= 0 { ast_clen(chk_fn_node) } else { 0 }
        if chk_fn_node >= 0 {
            var expected_params: i64 = 0
            var pi: i64 = 0
            while pi < mfcl {
                if g_n_kind[ast_child(chk_fn_node, pi)] == NK_PARAM { expected_params += 1 }
                pi += 1
            }
            expected_params -= chk_fn_skip_self
            if nargs != expected_params {
                let lbl = if recv_is_path { str.concat(sym_str(recv_sym), str.concat(".", sym_str(msym))) } else { sym_str(msym) }
                diag_error(
                    "arity_mismatch",
                    str.concat("function `", str.concat(lbl, str.concat("` expects ", str.concat(str.from_i64(expected_params), str.concat(" argument(s), got ", str.from_i64(nargs)))))),
                    g_n_start[e], g_n_end[e], ""
                )
            }
        }
        let maprov_mark: i64 = g_call_arg_provs.len()
        var margs_may_mutate = false
        var mp_cursor: i64 = 0
        var mp_idx: i64 = 0
        var i: i64 = 0
        while i < nargs {
            let arg = ast_child(e, i)
            let aval: i64 = g_n_i0[arg]
            var amode: i64 = g_n_i1[arg]
            var param_node: i64 = -1
            var param_ty_node: i64 = -1
            if chk_fn_node >= 0 {
                let want_idx = i + chk_fn_skip_self
                while mp_cursor < mfcl {
                    let ch = ast_child(chk_fn_node, mp_cursor)
                    mp_cursor += 1
                    if g_n_kind[ch] == NK_PARAM {
                        if mp_idx == want_idx {
                            if g_n_i0[ch] != PM_READ { amode = g_n_i0[ch] }
                            param_node = ch
                            param_ty_node = g_n_i1[ch]
                            mp_idx += 1
                            break
                        }
                        mp_idx += 1
                    }
                }
            }
            if chk_fn_node >= 0 && (g_n_i0[chk_fn_node] & FN_HAS_REQ) != 0 && !margs_may_mutate && chk_expr_may_mutate(aval) {
                margs_may_mutate = true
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
            let atn = g_chk_last_tn
            let atnode = g_chk_last_tnode
            let atup = g_chk_last_tup
            let aity = g_chk_last_ity
            let aprov = g_chk_last_prov
            let aarena = g_chk_last_arena
            g_call_arg_provs.push(aprov)
            g_call_arg_arenas.push(aarena)
            g_chk_cl_hint_p0 = sh0
            g_chk_cl_hint_p1 = sh1
            g_chk_cl_hint_tn0 = stn0
            if param_ty_node >= 0 {
                let ptk: i64 = g_n_kind[param_ty_node]
                let pty_m = chk_ty_from_type_node(param_ty_node)
                let p_may_alias = g_chk_has_alias != 0 && ptk == NK_TY_PATH && (sym_flags(g_n_sym1[param_ty_node]) & SYMF_PRIM_ANY) == 0
                if !(!p_may_alias && ptk == NK_TY_PATH && pty_m == aty && pty_m != TY_NAMED && (pty_m != TY_INT || chk_ity_from_sym(g_n_sym1[param_ty_node]) == ITY_NONE)) {
                    let saved_osym = g_cur_owner_sym
                    let saved_otn = g_cur_owner_tnode
                    if chk_fn_node == impl_fn_node && r_tnode >= 1 {
                        g_cur_owner_sym = g_n_sym0[r_tnode - 1]
                        g_cur_owner_tnode = r_tnode
                    } else if chk_fn_node == static_impl_fn {
                        let osym = g_n_sym1[static_impl_fn]
                        if osym > 0 {
                            g_cur_owner_sym = osym
                            var od = mod_resolve_local_sym(g_n_mod[static_impl_fn], osym)
                            if od >= 0 && (g_n_kind[od] == NK_STRUCT || g_n_kind[od] == NK_ENUM) { g_cur_owner_tnode = od + 1 }
                        }
                    }
                    chk_check_value_lazy(
                        pty_m,
                        chk_tnode_from_type_node(param_ty_node),
                        chk_tup_from_type_node(param_ty_node),
                        chk_ity_from_type_node(param_ty_node),
                        param_ty_node,
                        aty, atnode, atup, aity, aval, param_node,
                        CHK_CTX_MARG, if recv_is_path { recv_sym } else { 0 }, msym,
                        g_n_start[aval], g_n_end[aval]
                    )
                    g_cur_owner_sym = saved_osym
                    g_cur_owner_tnode = saved_otn
                }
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
                // Guard against pushing arena-allocated or escaping borrowed/local values into outer Vec
                if g_cur_fn_is_generic_tmpl == 0 {
                    if (aarena > 0 || (g_cur_arena_depth > 0 && chk_is_arena_alloc_type(aty, atn, atnode, atup))) && g_arena_loc_marks.len() > 0 {
                        if rli < 0 || rli < g_arena_loc_marks[g_arena_loc_marks.len() - 1] {
                            diag_error("arena_escape", "cannot push arena-allocated value into outer `Vec`", g_n_start[aval], g_n_end[aval], "allocate outside `with Arena.new()`")
                        }
                    }
                    if amode != PM_TAKE && chk_is_noncopy_type(aty, atn, atnode, atup) {
                        var aorig: i64 = aprov
                        if aorig == 0 && aval >= 0 && g_n_kind[aval] == NK_PATH &&
                            (chk_is_droppable_type(aty, atn, atnode) || aty == TY_STR)
                        {
                            let alidx = loc_find_sym(g_n_sym0[aval])
                            if alidx >= 0 && ((g_loc_flags[alidx] & LF_OWNED_VAL) != 0 || (g_loc_flags[alidx] & LF_TAKE_PARAM) != 0) {
                                aorig = alidx + 1
                            }
                        }
                        if aorig != 0 && aorig != PROV_STATIC_REF {
                            if rli < 0 {
                                diag_error("borrowed_value_escape", "cannot push borrowed or local value into `static mut` `Vec`", g_n_start[aval], g_n_end[aval], "transfer ownership with `take` or clone it")
                            } else if (g_loc_flags[rli] & LF_PARAM) != 0 && (g_loc_flags[rli] & LF_TAKE_PARAM) == 0 {
                                let bad_o = chk_prov_has_non_self_origin(aorig, rli)
                                if bad_o > 0 {
                                    diag_error("borrowed_value_escape", "cannot push borrowed or local value into `mut` parameter `Vec`", g_n_start[aval], g_n_end[aval], "transfer ownership with `take` or clone it")
                                }
                            } else {
                                let bad_inner = chk_prov_has_local_at_or_above(aorig, g_loc_blk_depth[rli] + 1)
                                if bad_inner > 0 {
                                    diag_error(
                                        "dangling_ref_escape",
                                        str.concat("cannot push value borrowing inner local `", str.concat(chk_origin_label(bad_inner), "` into outer `Vec`")),
                                        g_n_start[aval], g_n_end[aval],
                                        "declare the value in the outer scope or clone it"
                                    )
                                } else {
                                    g_loc_prov[rli] = prov_union(g_loc_prov[rli], aorig)
                                }
                            }
                        }
                    }
                }
            }
            if amode == PM_TAKE {
                check_take_source(aval, g_n_start[aval], g_n_end[aval])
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
                if margs_may_mutate {
                    g_req_called_fns.insert(mod_fn_node)
                    g_req_unproved_fns.insert(mod_fn_node)
                } else {
                    let lbl = if recv_is_path { str.concat(sym_str(recv_sym), str.concat(".", sym_str(msym))) } else { sym_str(msym) }
                    check_call_preconds(mod_fn_node, e, -1, lbl)
                }
            }
            let rty_n: i64 = g_n_i1[mod_fn_node]
            let rprov = chk_call_subst_ret_prov(mod_fn_node, e, -1, 0, maprov_mark, nargs)
            g_call_arg_provs.set_len(maprov_mark)
            g_call_arg_arenas.set_len(maprov_mark)
            let res_ty = chk_ty_from_type_node(rty_n)
            let res_tn = chk_tname_from_type_node(rty_n)
            let res_tnode = chk_tnode_from_type_node(rty_n)
            let res_tup = chk_tup_from_type_node(rty_n)
            g_chk_last_tn = res_tn
            g_chk_last_tnode = res_tnode
            g_chk_last_tup = res_tup
            g_chk_last_ity = chk_ity_from_type_node(rty_n)
            g_chk_last_prov = rprov
            g_chk_last_is_ref_val = if rty_n >= 0 && g_n_kind[rty_n] == NK_TY_REF { 1 } else { 0 }
            g_chk_last_is_mut = if rty_n >= 0 && g_n_kind[rty_n] == NK_TY_REF && g_n_i0[rty_n] != 0 { 1 } else { 0 }
            g_chk_last_arena = if g_cur_arena_depth > 0 && chk_is_arena_alloc_type(res_ty, res_tn, res_tnode, res_tup) { g_cur_arena_depth } else { 0 }
            return res_ty
        } else if static_impl_fn >= 0 {
            if (g_n_i0[static_impl_fn] & FN_HAS_REQ) != 0 {
                if margs_may_mutate {
                    g_req_called_fns.insert(static_impl_fn)
                    g_req_unproved_fns.insert(static_impl_fn)
                } else {
                    check_call_preconds(static_impl_fn, e, -1, sym_str(msym))
                }
            }
            let rty_n: i64 = g_n_i1[static_impl_fn]
            let rprov = chk_call_subst_ret_prov(static_impl_fn, e, -1, 0, maprov_mark, nargs)
            g_call_arg_provs.set_len(maprov_mark)
            g_call_arg_arenas.set_len(maprov_mark)
            if rty_n >= 0 {
                let saved_osym = g_cur_owner_sym
                let saved_otn = g_cur_owner_tnode
                let osym = g_n_sym1[static_impl_fn]
                if osym > 0 {
                    g_cur_owner_sym = osym
                    let od = mod_resolve_local_sym(g_n_mod[static_impl_fn], osym)
                    if od >= 0 && (g_n_kind[od] == NK_STRUCT || g_n_kind[od] == NK_ENUM) { g_cur_owner_tnode = od + 1 }
                }
                let res_tn = chk_tname_from_type_node(rty_n)
                let res_tnode = chk_tnode_from_type_node(rty_n)
                let res_tup = chk_tup_from_type_node(rty_n)
                g_chk_last_tn = res_tn
                g_chk_last_tnode = res_tnode
                g_chk_last_tup = res_tup
                g_chk_last_ity = chk_ity_from_type_node(rty_n)
                let res_ty = chk_ty_from_type_node(rty_n)
                g_cur_owner_sym = saved_osym
                g_cur_owner_tnode = saved_otn
                g_chk_last_prov = rprov
                g_chk_last_is_ref_val = if g_n_kind[rty_n] == NK_TY_REF { 1 } else { 0 }
                g_chk_last_is_mut = if g_n_kind[rty_n] == NK_TY_REF && g_n_i0[rty_n] != 0 { 1 } else { 0 }
                g_chk_last_arena = if g_cur_arena_depth > 0 && chk_is_arena_alloc_type(res_ty, res_tn, res_tnode, res_tup) { g_cur_arena_depth } else { 0 }
                return res_ty
            }
        } else if impl_fn_node >= 0 {
            if (g_n_i0[impl_fn_node] & FN_HAS_REQ) != 0 {
                if margs_may_mutate {
                    g_req_called_fns.insert(impl_fn_node)
                    g_req_unproved_fns.insert(impl_fn_node)
                } else {
                    check_call_preconds(impl_fn_node, e, recv, sym_str(msym))
                }
            }
            let rprov = chk_call_subst_ret_prov(impl_fn_node, e, recv, r_prov, maprov_mark, nargs)
            g_call_arg_provs.set_len(maprov_mark)
            g_call_arg_arenas.set_len(maprov_mark)
            if r_tnode >= 1 && !is_ui_handle {
                let rty_n: i64 = g_n_i1[impl_fn_node]
                if rty_n >= 0 {
                    let saved_osym = g_cur_owner_sym
                    let saved_otn = g_cur_owner_tnode
                    g_cur_owner_sym = g_n_sym0[r_tnode - 1]
                    g_cur_owner_tnode = r_tnode
                    let res_tn = chk_tname_from_type_node(rty_n)
                    let res_tnode = chk_tnode_from_type_node(rty_n)
                    let res_tup = chk_tup_from_type_node(rty_n)
                    g_chk_last_tn = res_tn
                    g_chk_last_tnode = res_tnode
                    g_chk_last_tup = res_tup
                    g_chk_last_ity = chk_ity_from_type_node(rty_n)
                    let res_ty = chk_ty_from_type_node(rty_n)
                    g_cur_owner_sym = saved_osym
                    g_cur_owner_tnode = saved_otn
                    g_chk_last_prov = rprov
                    g_chk_last_is_ref_val = if g_n_kind[rty_n] == NK_TY_REF { 1 } else { 0 }
                    g_chk_last_is_mut = if g_n_kind[rty_n] == NK_TY_REF && g_n_i0[rty_n] != 0 { 1 } else { 0 }
                    g_chk_last_arena = if g_cur_arena_depth > 0 && chk_is_arena_alloc_type(res_ty, res_tn, res_tnode, res_tup) { g_cur_arena_depth } else if rprov != 0 { r_arena } else { 0 }
                    return res_ty
                }
            }
        } else {
            g_call_arg_provs.set_len(maprov_mark)
            g_call_arg_arenas.set_len(maprov_mark)
        }
        // Ambient builtin constructors (`Vec.new()`, `Bytes.new()`, `StrVec.new()`, `StringBuilder.new()`, `Arena.new()`)
        if chk_is_vec_init(e) {
            g_chk_last_tn = SYM_VEC
            g_chk_last_tnode = 0 - SYM_VEC - 100
            g_chk_last_tup = 0
            g_chk_last_ity = 0
            g_chk_last_prov = 0
            g_chk_last_arena = 0
            g_chk_last_is_ref_val = 0
            g_chk_last_is_mut = 0
            return TY_NAMED
        }
        if recv_is_path && loc_find_sym(recv_sym) < 0 {
            if recv_sym == SYM_BYTES && (msym == SYM_NEW || msym == SYM_WITH_CAPACITY || msym == SYM_ZEROED || msym == CS_FROM_STR) {
                g_chk_last_tn = SYM_BYTES
                g_chk_last_tnode = 0 - SYM_BYTES - 100
                g_chk_last_prov = 0
                g_chk_last_arena = 0
                g_chk_last_is_ref_val = 0
                g_chk_last_is_mut = 0
                return TY_NAMED
            }
            if recv_sym == SYM_STRVEC && (msym == SYM_NEW || msym == SYM_WITH_CAPACITY) {
                g_chk_last_tn = SYM_STRVEC
                g_chk_last_tnode = 0 - SYM_STRVEC - 100
                g_chk_last_prov = 0
                g_chk_last_arena = 0
                g_chk_last_is_ref_val = 0
                g_chk_last_is_mut = 0
                return TY_NAMED
            }
            if recv_sym == SYM_SB && (msym == SYM_NEW || msym == SYM_WITH_CAPACITY) {
                g_chk_last_tn = SYM_SB
                g_chk_last_tnode = 0 - SYM_SB - 100
                g_chk_last_prov = 0
                g_chk_last_arena = 0
                g_chk_last_is_ref_val = 0
                g_chk_last_is_mut = 0
                return TY_NAMED
            }
            if recv_sym == SYM_ARENA && msym == SYM_NEW {
                g_chk_last_tn = SYM_ARENA
                g_chk_last_tnode = 0 - SYM_ARENA - 100
                g_chk_last_prov = 0
                g_chk_last_arena = 0
                g_chk_last_is_ref_val = 0
                g_chk_last_is_mut = 0
                return TY_NAMED
            }
        }
        let ret_tn = chk_method_ret_tname(recv, msym, r_tn)
        g_chk_last_tn = ret_tn
        g_chk_last_tnode = if ret_tn > 0 && chk_is_ambient_builtin_sym(ret_tn) { 0 - ret_tn - 100 } else { TNODE_NONE }
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        g_chk_last_prov = 0
        g_chk_last_arena = 0
        g_chk_last_is_ref_val = 0
        g_chk_last_is_mut = 0
        return chk_method_ret_ty(recv, msym, recv_ty, r_tn, mod_fn_node)
    }

    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fsym: i64 = g_n_sym0[e]
        let _ = check_expr(base, false)
        let base_tn = g_chk_last_tn
        let base_tnode = g_chk_last_tnode
        let base_tup = g_chk_last_tup
        let base_prov = g_chk_last_prov
        let base_arena = g_chk_last_arena
        let base_is_mut = g_chk_last_is_mut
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
                        chk_mark_fn_refines_unproved(sym)
                        g_chk_last_tn = 0
                        g_chk_last_tnode = 0
                        g_chk_last_tup = 0
                        g_chk_last_ity = 0
                        return TY_FN
                    } else if g_n_kind[sym] == NK_CONST || g_n_kind[sym] == NK_STATIC {
                        let gk = (tmod << 32) | (g_res_sym & 0xFFFFFFFF)
                        g_chk_last_tn = g_global_tn.get_or(gk, 0)
                        g_chk_last_tnode = g_global_tnode.get_or(gk, 0)
                        g_chk_last_tup = g_global_tup.get_or(gk, 0)
                        g_chk_last_ity = g_global_ity.get_or(gk, 0)
                        return g_global_ty.get_or(gk, TY_ANY)
                    }
                    g_chk_last_tn = 0
                    g_chk_last_tnode = 0
                    g_chk_last_tup = 0
                    g_chk_last_ity = 0
                    return TY_ANY
                }
                // Enum unit variant access `Color.Red`
                let en = chk_resolve_enum_node(bsym)
                if en >= 0 {
                    let vnode = chk_find_enum_variant(en, fsym)
                    if vnode >= 0 {
                        if g_n_i0[vnode] > 0 {
                            diag_error(
                                "arity_mismatch",
                                str.concat("enum variant `", str.concat(sym_str(bsym), str.concat(".", str.concat(sym_str(fsym), str.concat("` expects ", str.concat(str.from_i64(g_n_i0[vnode]), " argument(s), got 0")))))),
                                g_n_start[e], g_n_end[e], ""
                            )
                        }
                        g_chk_last_tn = g_n_sym0[en]
                        g_chk_last_tnode = en + 1
                        g_chk_last_tup = 0
                        g_chk_last_ity = 0
                        return TY_NAMED
                    }
                    diag_error(
                        "unknown_variant",
                        str.concat("enum `", str.concat(sym_str(bsym), str.concat("` has no variant `", str.concat(sym_str(fsym), "`")))),
                        g_n_start[e], g_n_end[e], ""
                    )
                    g_chk_last_tn = g_n_sym0[en]
                    g_chk_last_tnode = en + 1
                    g_chk_last_tup = 0
                    g_chk_last_ity = 0
                    return TY_NAMED
                }
            }
        } else if base >= 0 && g_n_kind[base] == NK_FIELD_ACCESS {
            // Module-qualified enum unit variant `mod.Color.Red`
            let b0: i64 = g_n_i0[base]
            if b0 >= 0 && g_n_kind[b0] == NK_PATH && loc_find_sym(g_n_sym0[b0]) < 0 {
                let tmod = mod_resolve_alias_sym(g_cur_mod, g_n_sym0[b0])
                if tmod >= 0 {
                    let en = mod_resolve_member_sym(tmod, g_n_sym0[base])
                    if en >= 0 && g_n_kind[en] == NK_ENUM {
                        let vnode = chk_find_enum_variant(en, fsym)
                        if vnode >= 0 {
                            if g_n_i0[vnode] > 0 {
                                diag_error(
                                    "arity_mismatch",
                                    str.concat("enum variant `", str.concat(sym_str(g_n_sym0[en]), str.concat(".", str.concat(sym_str(fsym), str.concat("` expects ", str.concat(str.from_i64(g_n_i0[vnode]), " argument(s), got 0")))))),
                                    g_n_start[e], g_n_end[e], ""
                                )
                            }
                            g_chk_last_tn = g_n_sym0[en]
                            g_chk_last_tnode = en + 1
                            g_chk_last_tup = 0
                            g_chk_last_ity = 0
                            return TY_NAMED
                        }
                    }
                }
            }
        }
        // Tuple element projection `t.0`, `t.1`, ...
        if base_tup > 0 {
            let tidx = sym_parse_tuple_idx(fsym)
            if tidx >= 0 {
                let tok = chk_tup_elem_slice(sym_str(base_tup), tidx)
                if str.len(tok) > 0 {
                    let fty = chk_tup_elem_ty(tok)
                    let ftn = chk_tup_elem_tname(tok)
                    let ftnode = chk_tup_elem_tnode(tok)
                    let ftup = chk_tup_elem_tup(tok)
                    g_chk_last_tn = ftn
                    g_chk_last_tnode = ftnode
                    g_chk_last_tup = ftup
                    g_chk_last_ity = ITY_NONE
                    g_chk_last_is_mut = base_is_mut
                    if chk_is_noncopy_type(fty, ftn, ftnode, ftup) {
                        g_chk_last_prov = base_prov
                        g_chk_last_arena = base_arena
                    } else {
                        g_chk_last_prov = 0
                        g_chk_last_arena = 0
                    }
                    return fty
                }
            }
        }
        var snode: i64 = -1
        if base_tnode >= 1 && g_n_kind[base_tnode - 1] == NK_STRUCT {
            snode = base_tnode - 1
        } else if base_tn > 0 {
            snode = chk_resolve_struct_node(base_tn)
        }
        if snode >= 0 {
            let fnode = chk_find_struct_field(snode, fsym)
            if fnode >= 0 {
                let fty: i64 = g_n_i0[fnode]
                let rft = chk_ty_from_type_node(fty)
                let rftn = chk_tname_from_type_node(fty)
                let rftnode = chk_tnode_from_type_node(fty)
                let rftup = chk_tup_from_type_node(fty)
                g_chk_last_tn = rftn
                g_chk_last_tnode = rftnode
                g_chk_last_tup = rftup
                g_chk_last_ity = chk_ity_from_type_node(fty)
                g_chk_last_field_ty = fty
                g_chk_last_is_mut = base_is_mut
                if chk_is_noncopy_type(rft, rftn, rftnode, rftup) {
                    var fp = base_prov
                    if fp == 0 && base >= 0 && g_n_kind[base] == NK_PATH && g_struct_has_drop.contains(snode) {
                        let bidx = loc_find_sym(g_n_sym0[base])
                        if bidx >= 0 { fp = bidx + 1 }
                    }
                    g_chk_last_prov = fp
                    g_chk_last_arena = base_arena
                } else {
                    g_chk_last_prov = 0
                    g_chk_last_arena = 0
                }
                return rft
            }
        }
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        g_chk_last_prov = 0
        g_chk_last_arena = 0
        g_chk_last_is_mut = base_is_mut
        return TY_ANY
    }

    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        let inner: i64 = g_n_i1[e]
        if op == UOP_NEG && inner >= 0 && g_n_kind[inner] == NK_LIT_INT && g_n_sym1[inner] > 0 {
            let sity = chk_ity_from_sym(g_n_sym1[inner])
            if sity != ITY_NONE {
                chk_check_int_lit_range_ity(sity, e, g_n_start[e], g_n_end[e])
                g_chk_last_ity = sity
                return TY_INT
            }
        }
        let it = check_expr(inner, false)
        let itn = g_chk_last_tn
        let itnode = g_chk_last_tnode
        let itup = g_chk_last_tup
        let iity = g_chk_last_ity
        let iprov = g_chk_last_prov
        let iarena = g_chk_last_arena
        if op == UOP_TAKE {
            check_take_source(inner, g_n_start[e], g_n_end[e])
            check_active_borrows(inner, false, g_n_start[e], g_n_end[e])
            mark_moved(inner, g_n_start[e], g_n_end[e])
        } else if op == UOP_MUT {
            check_place_mutable(inner, g_n_start[e], g_n_end[e])
        } else if op == UOP_NOT {
            if it != TY_ANY && it != TY_BOOL {
                diag_error("type_mismatch", str.concat("cannot apply `!` to `", str.concat(chk_ty_label(it), "`")), g_n_start[e], g_n_end[e], "")
            }
            g_chk_last_tn = 0
            g_chk_last_tnode = 0
            g_chk_last_tup = 0
            g_chk_last_ity = 0
            g_chk_last_prov = 0
            g_chk_last_arena = 0
            return TY_BOOL
        } else if op == UOP_BITNOT {
            g_chk_last_tn = if it == TY_SIMD { itn } else { 0 }
            g_chk_last_tnode = 0
            g_chk_last_tup = 0
            g_chk_last_ity = 0
            g_chk_last_prov = 0
            g_chk_last_arena = 0
            return if it == TY_SIMD { TY_SIMD } else { TY_INT }
        }
        if op == UOP_MUT || op == UOP_TAKE {
            g_chk_last_tn = itn
            g_chk_last_tnode = itnode
            g_chk_last_tup = itup
            g_chk_last_ity = iity
            g_chk_last_prov = if op == UOP_TAKE { 0 } else { iprov }
            g_chk_last_arena = iarena
            g_chk_last_is_mut = if op == UOP_MUT { 1 } else { 0 }
        } else {
            g_chk_last_tn = 0
            g_chk_last_tnode = 0
            g_chk_last_tup = 0
            g_chk_last_ity = 0
            g_chk_last_prov = 0
            g_chk_last_arena = 0
        }
        return it
    }

    if k == NK_IF {
        let is_tail = g_chk_checking_tail
        let in_ret = g_chk_in_ret_pos
        if is_tail != 0 { g_chk_checking_tail = 0 }
        if in_ret != 0 { g_chk_in_ret_pos = 0 }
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
            g_snap_cv.push(g_loc_const[i])
            i += 1
        }
        apply_dbm_guard(cond)
        bind_condition_locals(cond)
        if else_e >= 0 {
            g_chk_checking_tail = is_tail
            g_chk_in_ret_pos = in_ret
        }
        let then_ty = check_block_with_void(then_b, discarded)
        g_chk_checking_tail = 0
        g_chk_in_ret_pos = 0
        let then_tn = g_chk_last_tn
        let then_tnode = g_chk_last_tnode
        let then_tup = g_chk_last_tup
        let then_ity = g_chk_last_ity
        let then_prov = g_chk_last_prov
        let then_arena = g_chk_last_arena
        let then_is_ref = g_chk_last_is_ref_val
        let then_is_mut = g_chk_last_is_mut
        loc_truncate(nloc)
        let then_mark = g_snap_fl.len()
        i = 0
        while i < nloc {
            g_snap_fl.push(g_loc_flags[i])
            g_snap_lt.push(g_loc_lt_len[i])
            g_snap_hr.push(g_loc_headroom[i])
            g_snap_lo.push(g_loc_len_of[i])
            g_snap_cv.push(g_loc_const[i])
            let pi = pre_mark + i
            g_loc_flags[i] = g_snap_fl[pi]
            g_loc_lt_len[i] = g_snap_lt[pi]
            g_loc_headroom[i] = g_snap_hr[pi]
            g_loc_len_of[i] = g_snap_lo[pi]
            g_loc_const[i] = g_snap_cv[pi]
            i += 1
        }
        let then_exits = expr_always_exits(then_b)
        if else_e < 0 && then_exits {
            g_snap_fl.set_len(pre_mark)
            g_snap_lt.set_len(pre_mark)
            g_snap_hr.set_len(pre_mark)
            g_snap_lo.set_len(pre_mark)
            g_snap_cv.set_len(pre_mark)
            apply_dbm_neg_guard(cond)
            g_chk_last_tn = then_tn
            g_chk_last_tnode = then_tnode
            g_chk_last_tup = then_tup
            g_chk_last_ity = then_ity
            g_chk_last_prov = then_prov
            g_chk_last_arena = then_arena
            g_chk_last_is_ref_val = then_is_ref
            g_chk_last_is_mut = then_is_mut
            return then_ty
        }
        if else_e < 0 && is_tail != 0 {
            if g_cur_fn_has_ens != 0 && g_cur_fn_node >= 0 { g_ens_unproved_fns.insert(g_cur_fn_node) }
            if g_cur_fn_ret_refine >= 0 {
                g_refine_unproved.insert(g_cur_fn_ret_refine)
                if g_cur_fn_node >= 0 { g_refine_unproved.insert(g_cur_fn_node) }
            }
        }
        var else_ty: i64 = TY_ANY
        var else_tn: i64 = 0
        var else_tnode: i64 = 0
        var else_tup: i64 = 0
        var else_ity: i64 = 0
        var else_prov: i64 = 0
        var else_arena: i64 = 0
        var else_is_ref: i64 = 0
        var else_is_mut: i64 = 0
        if else_e >= 0 {
            apply_dbm_neg_guard(cond)
            g_chk_checking_tail = is_tail
            g_chk_in_ret_pos = in_ret
            else_ty = check_expr(else_e, discarded)
            g_chk_checking_tail = 0
            g_chk_in_ret_pos = 0
            else_tn = g_chk_last_tn
            else_tnode = g_chk_last_tnode
            else_tup = g_chk_last_tup
            else_ity = g_chk_last_ity
            else_prov = g_chk_last_prov
            else_arena = g_chk_last_arena
            else_is_ref = g_chk_last_is_ref_val
            else_is_mut = g_chk_last_is_mut
        }
        i = 0
        while i < nloc {
            let efl: i64 = g_loc_flags[i]
            let tfl: i64 = g_snap_fl[then_mark + i]
            let pfl: i64 = g_snap_fl[pre_mark + i]
            var joined_dbm = (tfl & efl) & LF_DBM_MASK
            if (joined_dbm & LF_HAS_CONST) != 0 && g_snap_cv[then_mark + i] != g_loc_const[i] {
                joined_dbm = joined_dbm & ~LF_HAS_CONST
            }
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
        g_snap_cv.set_len(pre_mark)
        let else_exits = else_e >= 0 && expr_always_exits(else_e)
        if then_exits && else_e >= 0 {
            g_chk_last_tn = else_tn
            g_chk_last_tnode = else_tnode
            g_chk_last_tup = else_tup
            g_chk_last_ity = else_ity
            g_chk_last_prov = else_prov
            g_chk_last_arena = else_arena
            g_chk_last_is_ref_val = else_is_ref
            g_chk_last_is_mut = else_is_mut
            return else_ty
        }
        if !discarded && else_e >= 0 && !then_exits && !else_exits {
            chk_check_value_against_type(
                then_ty, then_tnode, then_tup, then_ity, -1,
                else_ty, else_tnode, else_tup, else_ity, -1,
                e, "`if`/`else` branch type mismatch: ", g_n_start[else_e], g_n_end[else_e]
            )
        }
        g_chk_last_tn = then_tn
        g_chk_last_tnode = then_tnode
        g_chk_last_tup = then_tup
        g_chk_last_ity = then_ity
        g_chk_last_prov = if else_e >= 0 && !else_exits { prov_union(then_prov, else_prov) } else { then_prov }
        g_chk_last_arena = if else_e >= 0 && !else_exits && else_arena > then_arena { else_arena } else { then_arena }
        g_chk_last_is_ref_val = if then_is_ref != 0 || (else_e >= 0 && !else_exits && else_is_ref != 0) { 1 } else { 0 }
        g_chk_last_is_mut = if then_is_mut != 0 && (else_e < 0 || else_exits || else_is_mut != 0) { 1 } else { 0 }
        return then_ty
    }

    if k == NK_RETURN {
        let rv: i64 = g_n_i0[e]
        if rv >= 0 {
            let need_tail = if g_cur_fn_has_ens != 0 || g_cur_fn_ret_refine >= 0 { 1 } else { 0 }
            g_chk_checking_tail = need_tail
            g_chk_in_ret_pos = 1
            let rty = check_expr(rv, false)
            g_chk_checking_tail = 0
            g_chk_in_ret_pos = 0
            let rtn = g_chk_last_tn
            let rtnode = g_chk_last_tnode
            let rtup = g_chk_last_tup
            let rity = g_chk_last_ity
            let rprov = g_chk_last_prov
            let rarena = g_chk_last_arena
            let ris_mut = g_chk_last_is_mut
            check_return_ownership_and_escape(rv, rty, rtn, rtnode, rtup, rprov, rarena, ris_mut, g_n_start[e], g_n_end[e])
            let pass_ty_node: i64 = if g_cur_fn_ret_refine >= 0 { -1 } else { g_cur_fn_ret_ty_node }
            chk_check_value_against_type(
                g_cur_fn_ret_ty, g_cur_fn_ret_tnode, g_cur_fn_ret_tup, g_cur_fn_ret_ity, pass_ty_node,
                rty, rtnode, rtup, rity, rv, e,
                "return type mismatch: ", g_n_start[e], g_n_end[e]
            )
            if g_cur_fn_ret_refine >= 0 && g_cur_fn_ret_ty_node >= 0 {
                chk_check_int_lit_range_ty(g_cur_fn_ret_ty_node, rv, g_n_start[e], g_n_end[e])
            }
        } else {
            if g_cur_fn_has_ens != 0 && g_cur_fn_node >= 0 { g_ens_unproved_fns.insert(g_cur_fn_node) }
            if g_cur_fn_ret_refine >= 0 {
                g_refine_unproved.insert(g_cur_fn_ret_refine)
                if g_cur_fn_node >= 0 { g_refine_unproved.insert(g_cur_fn_node) }
            }
        }
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        g_chk_last_prov = 0
        g_chk_last_arena = 0
        return TY_ANY
    }

    if k == NK_BLOCK { return check_block(e) }

    if k == NK_WHILE {
        let cond: i64 = g_n_i0[e]
        let body: i64 = g_n_i1[e]
        let nloc = g_loc_flags.len()
        if dbm_has_any_facts(nloc) {
            dbm_prescan_loop_mutations_ctx(cond, nloc, -1)
            dbm_prescan_loop_mutations_ctx(body, nloc, cond)
        }
        let ct = check_expr(cond, false)
        if ct != TY_ANY && ct != TY_BOOL {
            diag_error("type_mismatch", str.concat("`while` condition must be `bool`, found `", str.concat(chk_ty_label(ct), "`")), g_n_start[cond], g_n_end[cond], "")
        }
        let smark = g_snap_fl.len()
        var i: i64 = 0
        while i < nloc {
            g_snap_fl.push(g_loc_flags[i])
            g_snap_lt.push(g_loc_lt_len[i])
            g_snap_hr.push(g_loc_headroom[i])
            g_snap_lo.push(g_loc_len_of[i])
            g_snap_cv.push(g_loc_const[i])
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
            var joined_dbm = (bfl & sfl) & LF_DBM_MASK
            if (joined_dbm & LF_HAS_CONST) != 0 && g_snap_cv[smark + i] != g_loc_const[i] {
                joined_dbm = joined_dbm & ~LF_HAS_CONST
            }
            let base_fl = (sfl & ~LF_DBM_MASK) | (bfl & LF_MOVED)
            g_loc_flags[i] = base_fl | joined_dbm
            g_loc_const[i] = g_snap_cv[smark + i]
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
        g_snap_cv.set_len(smark)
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
            if (fl & LF_NONNEG) != 0 && rhi >= 0 {
                if lt_vec != 0 || expr_len_of_vec(rhi) != 0 ||
                   (g_n_kind[rhi] == NK_LIT_INT && g_n_i0[rhi] >= 0 && g_n_i0[rhi] <= SAFE_IDX_MAX)
                {
                    fl = fl | LF_SAFE_IDX
                }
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
        let is_tail = g_chk_checking_tail
        let in_ret = g_chk_in_ret_pos
        if is_tail != 0 { g_chk_checking_tail = 0 }
        if in_ret != 0 { g_chk_in_ret_pos = 0 }
        let _ = check_expr(g_n_i0[e], false)
        let scrut_tnode = g_chk_last_tnode
        let scrut_tup = g_chk_last_tup
        var scrut_en: i64 = -1
        if scrut_tnode >= 1 && g_n_kind[scrut_tnode - 1] == NK_ENUM {
            scrut_en = scrut_tnode - 1
            chk_check_enum_exhaustiveness(e, scrut_en)
        }
        let nloc = g_loc_flags.len()
        let pre_mark = g_snap_fl.len()
        var si: i64 = 0
        while si < nloc {
            g_snap_fl.push(g_loc_flags[si])
            g_snap_lt.push(g_loc_lt_len[si])
            g_snap_hr.push(g_loc_headroom[si])
            g_snap_lo.push(g_loc_len_of[si])
            g_snap_cv.push(g_loc_const[si])
            si += 1
        }
        // Accumulator slice in g_snap_* for sound pointwise-intersection across arms
        let acc_mark = g_snap_fl.len()
        si = 0
        while si < nloc {
            g_snap_fl.push(g_snap_fl[pre_mark + si])
            g_snap_lt.push(g_snap_lt[pre_mark + si])
            g_snap_hr.push(g_snap_hr[pre_mark + si])
            g_snap_lo.push(g_snap_lo[pre_mark + si])
            g_snap_cv.push(g_snap_cv[pre_mark + si])
            si += 1
        }
        var acc_inited = false
        let n = ast_clen(e)
        var res_ty: i64 = TY_ANY
        var res_tn: i64 = 0
        var res_tnode: i64 = 0
        var res_tup: i64 = 0
        var res_prov: i64 = 0
        var res_arena: i64 = 0
        var res_is_ref: i64 = 0
        var res_is_mut: i64 = 1
        var res_set = false
        var res_mixed = false
        var has_irrefut = scrut_en >= 0
        var i: i64 = 0
        while i < n {
            // Restore pre-match DBM state before EVERY arm!
            si = 0
            while si < nloc {
                let pi = pre_mark + si
                g_loc_flags[si] = g_snap_fl[pi]
                g_loc_lt_len[si] = g_snap_lt[pi]
                g_loc_headroom[si] = g_snap_hr[pi]
                g_loc_len_of[si] = g_snap_lo[pi]
                g_loc_const[si] = g_snap_cv[pi]
                si += 1
            }
            let arm = ast_child(e, i)
            let mark = g_loc_flags.len()
            g_cur_blk_depth += 1
            let gd: i64 = g_n_i1[arm]
            if gd < 0 && chk_pat_is_irrefutable(g_n_i0[arm]) { has_irrefut = true }
            bind_match_pat_locals(g_n_i0[arm], scrut_en, scrut_tup)
            if gd >= 0 { let _ = check_expr(gd, false) }
            let abody: i64 = g_n_i2[arm]
            g_chk_checking_tail = is_tail
            g_chk_in_ret_pos = in_ret
            let aty = check_expr(abody, false)
            g_chk_checking_tail = 0
            g_chk_in_ret_pos = 0
            let atn = g_chk_last_tn
            let atnode = g_chk_last_tnode
            let atup = g_chk_last_tup
            let arm_exits = expr_always_exits(abody)
            var aprov = g_chk_last_prov
            let aarena = g_chk_last_arena
            let ais_ref = g_chk_last_is_ref_val
            let ais_mut = g_chk_last_is_mut
            if !arm_exits {
                if aprov != 0 { aprov = prov_escape_inner_locals(aprov, mark) }
                if g_cur_fn_ret_is_ref != 0 {
                    let ars = root_place_sym(abody)
                    if ars > 0 && loc_find_sym(ars) >= mark {
                        g_chk_last_escaped_name = sym_str(ars)
                        aprov = prov_add(aprov, PROV_ESCAPED_LOC)
                    }
                }
                res_prov = prov_union(res_prov, aprov)
                if aarena > res_arena { res_arena = aarena }
                if ais_ref != 0 { res_is_ref = 1 }
                if ais_mut == 0 { res_is_mut = 0 }
                // Join this arm's DBM state into accumulator
                if !acc_inited {
                    si = 0
                    while si < nloc {
                        let ai = acc_mark + si
                        g_snap_fl[ai] = g_loc_flags[si]
                        g_snap_lt[ai] = g_loc_lt_len[si]
                        g_snap_hr[ai] = g_loc_headroom[si]
                        g_snap_lo[ai] = g_loc_len_of[si]
                        g_snap_cv[ai] = g_loc_const[si]
                        si += 1
                    }
                    acc_inited = true
                } else {
                    si = 0
                    while si < nloc {
                        let ai = acc_mark + si
                        let afl: i64 = g_snap_fl[ai]
                        let bfl: i64 = g_loc_flags[si]
                        var joined_dbm = (afl & bfl) & LF_DBM_MASK
                        if (joined_dbm & LF_HAS_CONST) != 0 && g_snap_cv[ai] != g_loc_const[si] {
                            joined_dbm = joined_dbm & ~LF_HAS_CONST
                        }
                        g_snap_fl[ai] = (afl & ~LF_DBM_MASK) | ((afl | bfl) & LF_MOVED) | joined_dbm
                        if !dbm_id_eq(g_snap_lt[ai], g_loc_lt_len[si]) {
                            g_snap_lt[ai] = 0
                            g_snap_hr[ai] = 0
                        } else if g_loc_headroom[si] < g_snap_hr[ai] {
                            g_snap_hr[ai] = g_loc_headroom[si]
                        }
                        if !dbm_id_eq(g_snap_lo[ai], g_loc_len_of[si]) { g_snap_lo[ai] = 0 }
                        si += 1
                    }
                }
            }
            if !arm_exits && aty != TY_ANY {
                if !res_set {
                    res_ty = aty
                    res_tn = atn
                    res_tnode = atnode
                    res_tup = atup
                    res_set = true
                } else {
                    let mism = res_ty != aty ||
                        (res_ty == TY_NAMED && res_tnode != 0 && atnode != 0 && !chk_tnodes_same(res_tnode, atnode)) ||
                        (res_ty == TY_NAMED && res_tup > 0 && atup > 0 && !chk_tup_compat(res_tup, atup))
                    if mism {
                        res_mixed = true
                        if !discarded {
                            chk_check_value_against_type(
                                res_ty, res_tnode, res_tup, ITY_NONE, -1,
                                aty, atnode, atup, ITY_NONE, -1,
                                arm, "`match` arm type mismatch: ", g_n_start[abody], g_n_end[abody]
                            )
                        }
                    }
                }
            }
            g_cur_blk_depth -= 1
            loc_truncate(mark)
            i += 1
        }
        if is_tail != 0 && !has_irrefut {
            if g_cur_fn_has_ens != 0 && g_cur_fn_node >= 0 { g_ens_unproved_fns.insert(g_cur_fn_node) }
            if g_cur_fn_ret_refine >= 0 {
                g_refine_unproved.insert(g_cur_fn_ret_refine)
                if g_cur_fn_node >= 0 { g_refine_unproved.insert(g_cur_fn_node) }
            }
        }
        // Install joined DBM state (if non-exhaustive, also intersect with pre-match state!)
        si = 0
        while si < nloc {
            if acc_inited {
                let ai = acc_mark + si
                if !has_irrefut {
                    let pi = pre_mark + si
                    let afl: i64 = g_snap_fl[ai]
                    let pfl: i64 = g_snap_fl[pi]
                    var joined_dbm = (afl & pfl) & LF_DBM_MASK
                    if (joined_dbm & LF_HAS_CONST) != 0 && g_snap_cv[ai] != g_snap_cv[pi] {
                        joined_dbm = joined_dbm & ~LF_HAS_CONST
                    }
                    g_loc_flags[si] = (pfl & ~LF_DBM_MASK) | ((afl | pfl) & LF_MOVED) | joined_dbm
                    g_loc_const[si] = g_snap_cv[pi]
                    if !dbm_id_eq(g_snap_lt[ai], g_snap_lt[pi]) {
                        g_loc_lt_len[si] = 0
                        g_loc_headroom[si] = 0
                    } else {
                        g_loc_lt_len[si] = g_snap_lt[ai]
                        g_loc_headroom[si] = if g_snap_hr[ai] < g_snap_hr[pi] { g_snap_hr[ai] } else { g_snap_hr[pi] }
                    }
                    g_loc_len_of[si] = if dbm_id_eq(g_snap_lo[ai], g_snap_lo[pi]) { g_snap_lo[ai] } else { 0 }
                } else {
                    g_loc_flags[si] = g_snap_fl[ai]
                    g_loc_lt_len[si] = g_snap_lt[ai]
                    g_loc_headroom[si] = g_snap_hr[ai]
                    g_loc_len_of[si] = g_snap_lo[ai]
                    g_loc_const[si] = g_snap_cv[ai]
                }
            } else {
                let pi = pre_mark + si
                g_loc_flags[si] = g_snap_fl[pi]
                g_loc_lt_len[si] = g_snap_lt[pi]
                g_loc_headroom[si] = g_snap_hr[pi]
                g_loc_len_of[si] = g_snap_lo[pi]
                g_loc_const[si] = g_snap_cv[pi]
            }
            si += 1
        }
        g_snap_fl.set_len(pre_mark)
        g_snap_lt.set_len(pre_mark)
        g_snap_hr.set_len(pre_mark)
        g_snap_lo.set_len(pre_mark)
        g_snap_cv.set_len(pre_mark)
        g_chk_last_prov = res_prov
        g_chk_last_arena = res_arena
        g_chk_last_is_ref_val = res_is_ref
        g_chk_last_is_mut = if res_set { res_is_mut } else { 0 }
        if res_set && !res_mixed {
            g_chk_last_tn = res_tn
            g_chk_last_tnode = res_tnode
            g_chk_last_tup = res_tup
            g_chk_last_ity = 0
            return res_ty
        }
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        return TY_ANY
    }

    if k == NK_STRUCT_LIT {
        let ssym: i64 = g_n_sym0[e]
        let ms: i64 = g_n_sym1[e]
        var snode = chk_resolve_struct_lit(e)
        var enum_owner: i64 = -1
        if snode < 0 && ms > 0 {
            let en = chk_resolve_enum_node(ms)
            if en >= 0 {
                let vn = chk_find_enum_variant(en, ssym)
                if vn >= 0 {
                    snode = vn
                    enum_owner = en
                }
            }
        }
        let n = ast_clen(e)
        var seen_syms = Vec.with_capacity(n)
        var lit_prov: i64 = 0
        var lit_arena: i64 = 0
        var i: i64 = 0
        while i < n {
            let ch = ast_child(e, i)
            if g_n_kind[ch] == NK_ARG {
                let fsym: i64 = g_n_sym0[ch]
                let fval: i64 = g_n_i0[ch]
                let act_ty = check_expr(fval, false)
                let act_tn = g_chk_last_tn
                let act_tnode = g_chk_last_tnode
                let act_tup = g_chk_last_tup
                let act_ity = g_chk_last_ity
                let act_prov = g_chk_last_prov
                let act_arena = g_chk_last_arena
                if act_prov != 0 && chk_is_noncopy_type(act_ty, act_tn, act_tnode, act_tup) {
                    lit_prov = prov_union(lit_prov, act_prov)
                }
                if act_arena > lit_arena { lit_arena = act_arena }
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
                        chk_check_value_lazy(
                            chk_ty_from_type_node(fty_node),
                            chk_tnode_from_type_node(fty_node),
                            chk_tup_from_type_node(fty_node),
                            chk_ity_from_type_node(fty_node),
                            fty_node,
                            act_ty, act_tnode, act_tup, act_ity, fval, ch,
                            CHK_CTX_FIELD_INIT, fsym, ssym,
                            g_n_start[fval], g_n_end[fval]
                        )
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
        if enum_owner >= 0 {
            g_chk_last_tn = g_n_sym0[enum_owner]
            g_chk_last_tnode = enum_owner + 1
            if g_cur_arena_depth > 0 { lit_arena = g_cur_arena_depth }
        } else if snode >= 0 {
            g_chk_last_tn = g_n_sym0[snode]
            g_chk_last_tnode = snode + 1
            if g_cur_arena_depth > 0 && !g_struct_has_drop.contains(snode) { lit_arena = g_cur_arena_depth }
        } else {
            g_chk_last_tn = ssym
            g_chk_last_tnode = TNODE_NONE
            if g_cur_arena_depth > 0 { lit_arena = g_cur_arena_depth }
        }
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        g_chk_last_prov = lit_prov
        g_chk_last_arena = lit_arena
        g_chk_last_is_ref_val = 0
        g_chk_last_is_mut = 0
        return TY_NAMED
    }

    if k == NK_VIEW {
        let is_html = g_n_i0[e] == VIEW_HTML
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n { check_view_node(ast_child(e, i), is_html); i += 1 }
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        g_chk_last_prov = 0
        g_chk_last_arena = 0
        return if is_html { TY_STR } else { TY_NAMED }
    }

    if k == NK_ARRAY_LIT {
        let n = ast_clen(e)
        var aprov: i64 = 0
        var aarena: i64 = 0
        var i: i64 = 0
        while i < n {
            let et = check_expr(ast_child(e, i), false)
            if g_chk_last_prov != 0 && chk_is_noncopy_type(et, g_chk_last_tn, g_chk_last_tnode, g_chk_last_tup) {
                aprov = prov_union(aprov, g_chk_last_prov)
            }
            if g_chk_last_arena > aarena { aarena = g_chk_last_arena }
            i += 1
        }
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        g_chk_last_prov = aprov
        g_chk_last_arena = aarena
        return TY_NAMED
    }

    if k == NK_TUPLE {
        let n = ast_clen(e)
        if n == 0 {
            g_chk_last_tn = 0
            g_chk_last_tnode = 0
            g_chk_last_tup = 0
            g_chk_last_ity = 0
            g_chk_last_prov = 0
            g_chk_last_arena = 0
            return TY_ANY
        }
        var sb = StringBuilder.with_capacity(n * 4 + 2)
        sb.push_byte(40)
        var tprov: i64 = 0
        var tarena: i64 = if g_cur_arena_depth > 0 { g_cur_arena_depth } else { 0 }
        var i: i64 = 0
        while i < n {
            if i > 0 { sb.push_byte(44) }
            let ety = check_expr(ast_child(e, i), false)
            if g_chk_last_prov != 0 && chk_is_noncopy_type(ety, g_chk_last_tn, g_chk_last_tnode, g_chk_last_tup) {
                tprov = prov_union(tprov, g_chk_last_prov)
            }
            if g_chk_last_arena > tarena { tarena = g_chk_last_arena }
            chk_tup_encode_elem(ety, g_chk_last_tnode, g_chk_last_tup, mut sb)
            i += 1
        }
        sb.push_byte(41)
        g_chk_last_tn = 0
        g_chk_last_tnode = TNODE_TUPLE
        g_chk_last_tup = sym_intern_str(sb.finish())
        g_chk_last_ity = 0
        g_chk_last_prov = tprov
        g_chk_last_arena = tarena
        return TY_NAMED
    }

    if k == NK_CAST {
        let _ = check_expr(g_n_i0[e], false)
        let ty: i64 = g_n_i1[e]
        check_type_node(ty)
        g_chk_last_tn = chk_tname_from_type_node(ty)
        g_chk_last_tnode = chk_tnode_from_type_node(ty)
        g_chk_last_tup = chk_tup_from_type_node(ty)
        g_chk_last_ity = chk_ity_from_type_node(ty)
        return chk_ty_from_type_node(ty)
    }

    if k == NK_IS {
        let _ = check_expr(g_n_i0[e], false)
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        return TY_BOOL
    }

    if k == NK_TRY || k == NK_COMPTIME {
        let inner_ty = check_expr(g_n_i0[e], false)
        return inner_ty
    }

    if k == NK_THROW || k == NK_BECOME || k == NK_HANDLE {
        if k == NK_BECOME {
            if g_cur_fn_has_ens != 0 && g_cur_fn_node >= 0 { g_ens_unproved_fns.insert(g_cur_fn_node) }
            if g_cur_fn_ret_refine >= 0 {
                g_refine_unproved.insert(g_cur_fn_ret_refine)
                if g_cur_fn_node >= 0 { g_refine_unproved.insert(g_cur_fn_node) }
            }
        }
        let _ = check_expr(g_n_i0[e], false)
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        return TY_ANY
    }

    if k == NK_CATCH {
        let nloc = g_loc_flags.len()
        let smark = g_snap_fl.len()
        var si: i64 = 0
        while si < nloc {
            g_snap_fl.push(g_loc_flags[si])
            g_snap_lt.push(g_loc_lt_len[si])
            g_snap_hr.push(g_loc_headroom[si])
            g_snap_lo.push(g_loc_len_of[si])
            g_snap_cv.push(g_loc_const[si])
            si += 1
        }
        let ok_ty = check_expr(g_n_i0[e], false)
        let ok_tn = g_chk_last_tn
        let ok_tnode = g_chk_last_tnode
        let ok_tup = g_chk_last_tup
        let ok_prov = g_chk_last_prov
        let ok_arena = g_chk_last_arena
        let post_mark = g_snap_fl.len()
        si = 0
        while si < nloc {
            g_snap_fl.push(g_loc_flags[si])
            g_snap_lt.push(g_loc_lt_len[si])
            g_snap_hr.push(g_loc_headroom[si])
            g_snap_lo.push(g_loc_len_of[si])
            g_snap_cv.push(g_loc_const[si])
            let pi = smark + si
            g_loc_flags[si] = g_snap_fl[pi]
            g_loc_lt_len[si] = g_snap_lt[pi]
            g_loc_headroom[si] = g_snap_hr[pi]
            g_loc_len_of[si] = g_snap_lo[pi]
            g_loc_const[si] = g_snap_cv[pi]
            si += 1
        }
        if dbm_has_any_facts(nloc) { dbm_prescan_loop_mutations(g_n_i0[e], nloc) }
        let mark = g_loc_flags.len()
        let bsym: i64 = g_n_sym0[e]
        if bsym > 0 { loc_push(bsym, 0, 0, 0, 0, 0) }
        let _ = check_expr(g_n_i1[e], false)
        let c_prov = g_chk_last_prov
        let c_arena = g_chk_last_arena
        loc_truncate(mark)
        si = 0
        while si < nloc {
            let afl: i64 = g_snap_fl[post_mark + si]
            let bfl: i64 = g_loc_flags[si]
            var joined_dbm = (afl & bfl) & LF_DBM_MASK
            if (joined_dbm & LF_HAS_CONST) != 0 && g_snap_cv[post_mark + si] != g_loc_const[si] {
                joined_dbm = joined_dbm & ~LF_HAS_CONST
            }
            g_loc_flags[si] = (g_snap_fl[smark + si] & ~LF_DBM_MASK) | ((afl | bfl) & LF_MOVED) | joined_dbm
            if !dbm_id_eq(g_snap_lt[post_mark + si], g_loc_lt_len[si]) {
                g_loc_lt_len[si] = 0
                g_loc_headroom[si] = 0
            } else if g_snap_hr[post_mark + si] < g_loc_headroom[si] {
                g_loc_headroom[si] = g_snap_hr[post_mark + si]
            }
            if !dbm_id_eq(g_snap_lo[post_mark + si], g_loc_len_of[si]) { g_loc_len_of[si] = 0 }
            si += 1
        }
        g_snap_fl.set_len(smark)
        g_snap_lt.set_len(smark)
        g_snap_hr.set_len(smark)
        g_snap_lo.set_len(smark)
        g_snap_cv.set_len(smark)
        g_chk_last_tn = ok_tn
        g_chk_last_tnode = ok_tnode
        g_chk_last_tup = ok_tup
        g_chk_last_ity = 0
        g_chk_last_prov = prov_union(ok_prov, c_prov)
        g_chk_last_arena = if c_arena > ok_arena { c_arena } else { ok_arena }
        return ok_ty
    }

    if k == NK_RANGE {
        let _ = check_expr(g_n_i0[e], false)
        let _ = check_expr(g_n_i1[e], false)
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        g_chk_last_prov = 0
        g_chk_last_arena = 0
        return TY_ANY
    }

    if k == NK_CLOSURE {
        let mark = g_loc_flags.len()
        let saved_fn_node = g_cur_fn_node
        let saved_has_ens = g_cur_fn_has_ens
        let saved_ret_is_ref = g_cur_fn_ret_is_ref
        let saved_ret_is_mut_ref = g_cur_fn_ret_is_mut_ref
        let saved_ret_prov = g_cur_fn_ret_prov
        let saved_ret_allows_static = g_cur_fn_ret_allows_static
        let saved_ret_has_prov = g_cur_fn_ret_has_prov
        let saved_is_drop = g_cur_fn_is_drop
        let saved_ret_ty = g_cur_fn_ret_ty
        let saved_ret_ty_node = g_cur_fn_ret_ty_node
        let saved_ret_tnode = g_cur_fn_ret_tnode
        let saved_ret_tup = g_cur_fn_ret_tup
        let saved_ret_ity = g_cur_fn_ret_ity
        let saved_ret_refine = g_cur_fn_ret_refine
        let saved_tail = g_chk_checking_tail
        let saved_in_ret = g_chk_in_ret_pos
        let hp0 = g_chk_cl_hint_p0
        let hp1 = g_chk_cl_hint_p1
        let htn0 = g_chk_cl_hint_tn0
        g_chk_cl_hint_p0 = TY_ANY
        g_chk_cl_hint_p1 = TY_ANY
        g_chk_cl_hint_tn0 = 0
        let cl_rty_raw: i64 = g_n_i1[e]
        let cl_rty: i64 = if cl_rty_raw > 0 && g_n_kind[cl_rty_raw] >= NK_TY_PATH && g_n_kind[cl_rty_raw] <= NK_TY_REFINED { cl_rty_raw } else { -1 }
        if cl_rty >= 0 { check_type_node(cl_rty) }
        g_cur_fn_node = -1
        g_cur_fn_has_ens = 0
        g_cur_fn_ret_is_ref = if cl_rty >= 0 && g_n_kind[cl_rty] == NK_TY_REF { 1 } else { 0 }
        g_cur_fn_ret_is_mut_ref = if g_cur_fn_ret_is_ref != 0 && g_n_i0[cl_rty] != 0 { 1 } else { 0 }
        g_cur_fn_ret_prov = 0
        g_cur_fn_ret_allows_static = 0
        g_cur_fn_ret_has_prov = g_cur_fn_ret_is_ref
        g_cur_fn_is_drop = 0
        g_cur_fn_ret_ty = chk_ty_from_type_node(cl_rty)
        g_cur_fn_ret_ty_node = cl_rty
        g_cur_fn_ret_tnode = chk_tnode_from_type_node(cl_rty)
        g_cur_fn_ret_tup = chk_tup_from_type_node(cl_rty)
        g_cur_fn_ret_ity = chk_ity_from_type_node(cl_rty)
        g_cur_fn_ret_refine = chk_refine_from_type_node(cl_rty)
        g_chk_checking_tail = 0
        g_chk_in_ret_pos = 0
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n {
            let p = ast_child(e, i)
            var fl: i64 = LF_PARAM
            if g_n_i0[p] == PM_MUT || g_n_i0[p] == PM_TAKE { fl = fl | LF_MUT }
            if g_n_i0[p] == PM_TAKE { fl = fl | LF_TAKE_PARAM }
            let pty: i64 = g_n_i1[p]
            if pty >= 0 {
                check_type_node(pty)
                if g_n_kind[pty] == NK_TY_REF {
                    fl = fl | LF_REF
                    if g_n_i0[pty] != 0 { fl = fl | LF_MUT }
                }
            }
            var cty = chk_ty_from_type_node(pty)
            var ctn = chk_tname_from_type_node(pty)
            let ctnode = chk_tnode_from_type_node(pty)
            let ctup = chk_tup_from_type_node(pty)
            let city = chk_ity_from_type_node(pty)
            let cref = chk_refine_from_type_node(pty)
            if city == ITY_U8 || city == ITY_U16 || city == ITY_U32 { fl = fl | LF_NONNEG }
            if cty == TY_ANY {
                if i == 0 && hp0 != TY_ANY { cty = hp0 }
                else if i == 1 && hp1 != TY_ANY { cty = hp1 }
            }
            if ctn == 0 && i == 0 && htn0 > 0 { ctn = htn0 }
            loc_push_full(g_n_sym0[p], fl, 0, 0, 0, 0, cty, ctn, ctnode, ctup, city, cref)
            if cref >= 0 {
                apply_dbm_guard_subst(g_n_i1[cref], g_n_sym0[cref], g_n_sym0[p])
                g_refine_unproved.insert(cref)
                g_refine_unproved.insert(p)
            }
            i += 1
        }
        if g_cur_fn_ret_refine >= 0 { g_refine_unproved.insert(g_cur_fn_ret_refine) }
        let cl_body: i64 = g_n_i0[e]
        g_chk_in_ret_pos = 1
        let cl_bty = check_expr(cl_body, false)
        g_chk_in_ret_pos = 0
        let cl_btn = g_chk_last_tn
        let cl_btnode = g_chk_last_tnode
        let cl_btup = g_chk_last_tup
        let cl_bprov = g_chk_last_prov
        let cl_barena = g_chk_last_arena
        let cl_bmut = g_chk_last_is_mut
        if cl_body >= 0 && !expr_always_exits(cl_body) {
            check_return_ownership_and_escape(cl_body, cl_bty, cl_btn, cl_btnode, cl_btup, cl_bprov, cl_barena, cl_bmut, g_n_start[cl_body], g_n_end[cl_body])
        }
        let cap_prov = chk_scan_closure_free_prov(cl_body, mark)
        g_cur_fn_node = saved_fn_node
        g_cur_fn_has_ens = saved_has_ens
        g_cur_fn_ret_is_ref = saved_ret_is_ref
        g_cur_fn_ret_is_mut_ref = saved_ret_is_mut_ref
        g_cur_fn_ret_prov = saved_ret_prov
        g_cur_fn_ret_allows_static = saved_ret_allows_static
        g_cur_fn_ret_has_prov = saved_ret_has_prov
        g_cur_fn_is_drop = saved_is_drop
        g_cur_fn_ret_ty = saved_ret_ty
        g_cur_fn_ret_ty_node = saved_ret_ty_node
        g_cur_fn_ret_tnode = saved_ret_tnode
        g_cur_fn_ret_tup = saved_ret_tup
        g_cur_fn_ret_ity = saved_ret_ity
        g_cur_fn_ret_refine = saved_ret_refine
        g_chk_checking_tail = saved_tail
        g_chk_in_ret_pos = saved_in_ret
        loc_truncate(mark)
        g_chk_last_tn = 0
        g_chk_last_tnode = 0
        g_chk_last_tup = 0
        g_chk_last_ity = 0
        g_chk_last_prov = cap_prov
        g_chk_last_arena = if g_cur_arena_depth > 0 { g_cur_arena_depth } else { 0 }
        return TY_FN
    }

    if k == NK_WITH {
        let nh = ast_clen(e)
        let mark = g_active_with_effs.len()
        var is_arena_with = false
        var i: i64 = 0
        while i < nh {
            let h = ast_child(e, i)
            let _ = check_expr(h, false)
            if g_n_kind[h] == NK_METHOD_CALL {
                let r: i64 = g_n_i0[h]
                if r >= 0 && g_n_kind[r] == NK_PATH {
                    let rsym: i64 = g_n_sym0[r]
                    if rsym == SYM_ARENA { is_arena_with = true }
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
        if is_arena_with {
            g_cur_arena_depth += 1
            g_arena_loc_marks.push(g_loc_flags.len())
        }
        let wblk: i64 = g_n_i0[e]
        let wty = check_block_with_void(wblk, discarded)
        let wtn = g_chk_last_tn
        let wtnode = g_chk_last_tnode
        let wtup = g_chk_last_tup
        let wity = g_chk_last_ity
        let wprov = g_chk_last_prov
        var warena = g_chk_last_arena
        if is_arena_with {
            let this_depth = g_cur_arena_depth
            if !discarded && wblk >= 0 && g_n_i0[wblk] >= 0 && !expr_always_exits(wblk) {
                if warena >= this_depth || chk_is_arena_alloc_type(wty, wtn, wtnode, wtup) {
                    if !chk_is_droppable_type(wty, wtn, wtnode) {
                        diag_error(
                            "arena_escape",
                            "cannot return arena-allocated value from `with Arena.new()` block",
                            g_n_start[e], g_n_end[e],
                            "return a scalar/heap-owned value or allocate outside `with Arena.new()`"
                        )
                    }
                }
            }
            let _ = g_arena_loc_marks.pop()
            g_cur_arena_depth -= 1
            if warena >= this_depth { warena = 0 }
        }
        g_active_with_effs.set_len(mark)
        g_chk_last_tn = wtn
        g_chk_last_tnode = wtnode
        g_chk_last_tup = wtup
        g_chk_last_ity = wity
        g_chk_last_prov = wprov
        g_chk_last_arena = warena
        return wty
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

fn bind_tuple_pat_locals(pat: i64, tup_sig: i64, force_mut: bool) {
    if pat < 0 { return }
    let k: i64 = g_n_kind[pat]
    if k == NK_PAT_WILD { return }
    if k == NK_PAT_IDENT {
        let nsym: i64 = g_n_sym0[pat]
        if nsym != SYM_UNDERSCORE && nsym > 0 {
            let fl = if force_mut || g_n_i0[pat] != 0 { LF_MUT } else { 0 }
            let tnode = if tup_sig > 0 { TNODE_TUPLE } else { TNODE_NONE }
            let ty = if tup_sig > 0 { TY_NAMED } else { TY_ANY }
            loc_push_full(nsym, fl, 0, 0, 0, 0, ty, 0, tnode, tup_sig, ITY_NONE, -1)
        }
        return
    }
    if k == NK_PAT_TUPLE {
        let n = ast_clen(pat)
        let ts = if tup_sig > 0 { sym_str(tup_sig) } else { "" }
        if tup_sig > 0 {
            let ar = chk_tup_arity(ts)
            if ar > 0 && ar != n {
                diag_error(
                    "type_mismatch",
                    str.concat("tuple pattern arity mismatch: expected ", str.concat(str.from_i64(ar), str.concat(" element(s), found ", str.from_i64(n)))),
                    g_n_start[pat], g_n_end[pat], ""
                )
            }
        }
        var i: i64 = 0
        while i < n {
            let sub = ast_child(pat, i)
            let tok = if tup_sig > 0 { chk_tup_elem_slice(ts, i) } else { "" }
            if str.len(tok) > 0 {
                let sk: i64 = g_n_kind[sub]
                if sk == NK_PAT_IDENT {
                    let nsym: i64 = g_n_sym0[sub]
                    if nsym != SYM_UNDERSCORE && nsym > 0 {
                        let fl = if force_mut || g_n_i0[sub] != 0 { LF_MUT } else { 0 }
                        loc_push_full(
                            nsym, fl, 0, 0, 0, 0,
                            chk_tup_elem_ty(tok), chk_tup_elem_tname(tok),
                            chk_tup_elem_tnode(tok), chk_tup_elem_tup(tok),
                            ITY_NONE, -1
                        )
                    }
                } else if sk == NK_PAT_TUPLE {
                    bind_tuple_pat_locals(sub, chk_tup_elem_tup(tok), force_mut)
                } else {
                    bind_pattern_locals(sub)
                }
            } else {
                bind_tuple_pat_locals(sub, 0, force_mut)
            }
            i += 1
        }
        return
    }
    bind_pattern_locals(pat)
}

fn bind_match_pat_locals(pat: i64, scrut_en: i64, scrut_tup: i64) {
    if pat < 0 { return }
    let k: i64 = g_n_kind[pat]
    if k == NK_PAT_WILD { return }
    if k == NK_PAT_TUPLE && scrut_tup > 0 {
        bind_tuple_pat_locals(pat, scrut_tup, false)
        return
    }
    if k == NK_PAT_OR {
        let n = ast_clen(pat)
        var i: i64 = 0
        while i < n { bind_match_pat_locals(ast_child(pat, i), scrut_en, scrut_tup); i += 1 }
        return
    }
    if k == NK_PAT_VARIANT {
        let vsym: i64 = g_n_sym0[pat]
        var en = scrut_en
        if en < 0 {
            let ven = mod_resolve_variant_sym(g_cur_mod, vsym)
            if ven >= 0 && !chk_is_var_ambig(g_cur_mod, vsym) { en = ven }
        }
        let vnode = if en >= 0 { chk_find_enum_variant(en, vsym) } else { -1 }
        let n = ast_clen(pat)
        let nf = if vnode >= 0 { ast_clen(vnode) } else { 0 }
        var i: i64 = 0
        while i < n {
            let sub = ast_child(pat, i)
            if i < nf {
                let fty: i64 = g_n_i0[ast_child(vnode, i)]
                let sk: i64 = g_n_kind[sub]
                if sk == NK_PAT_IDENT {
                    let nsym: i64 = g_n_sym0[sub]
                    if nsym != SYM_UNDERSCORE && nsym > 0 {
                        let fl = if g_n_i0[sub] != 0 { LF_MUT } else { 0 }
                        loc_push_full(
                            nsym, fl, 0, 0, 0, 0,
                            chk_ty_from_type_node(fty), chk_tname_from_type_node(fty),
                            chk_tnode_from_type_node(fty), chk_tup_from_type_node(fty),
                            chk_ity_from_type_node(fty), chk_refine_from_type_node(fty)
                        )
                    }
                } else {
                    let sub_tn = chk_tnode_from_type_node(fty)
                    let sub_en = if sub_tn >= 1 && g_n_kind[sub_tn - 1] == NK_ENUM { sub_tn - 1 } else { -1 }
                    bind_match_pat_locals(sub, sub_en, chk_tup_from_type_node(fty))
                }
            } else {
                bind_pattern_locals(sub)
            }
            i += 1
        }
        return
    }
    if k == NK_PAT_IDENT {
        let nsym: i64 = g_n_sym0[pat]
        if nsym != SYM_UNDERSCORE && nsym > 0 {
            let fl = if g_n_i0[pat] != 0 { LF_MUT } else { 0 }
            if scrut_en >= 0 && chk_find_enum_variant(scrut_en, nsym) < 0 {
                loc_push_full(nsym, fl, 0, 0, 0, 0, TY_NAMED, g_n_sym0[scrut_en], scrut_en + 1, 0, ITY_NONE, -1)
            } else if scrut_tup > 0 {
                loc_push_full(nsym, fl, 0, 0, 0, 0, TY_NAMED, 0, TNODE_TUPLE, scrut_tup, ITY_NONE, -1)
            } else {
                loc_push(nsym, fl, 0, 0, 0, 0)
            }
        }
        return
    }
    bind_pattern_locals(pat)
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

// ---------------------------------------------------------------------------
// Function & Module Driver
// ---------------------------------------------------------------------------
fn check_fn_node(f: i64, owner_sym: i64) {
    let body: i64 = g_n_i2[f]
    if body < 0 { return }
    g_chk_fn_count += 1
    g_cur_mod = g_n_mod[f]
    g_cur_fn_node = f
    g_cur_fn_has_ens = if (g_n_i0[f] & FN_HAS_ENS) != 0 { 1 } else { 0 }
    g_cur_fn_body = body
    g_cur_owner_sym = owner_sym
    g_cur_owner_tnode = TNODE_NONE
    if owner_sym > 0 {
        if chk_is_ambient_builtin_sym(owner_sym) {
            g_cur_owner_tnode = 0 - owner_sym - 100
        } else {
            var od = chk_resolve_struct_node(owner_sym)
            if od < 0 { od = chk_resolve_enum_node(owner_sym) }
            if od >= 0 { g_cur_owner_tnode = od + 1 }
        }
    }
    g_cur_fn_is_drop = if g_n_sym0[f] == SYM_DROP { 1 } else { 0 }
    g_cur_fn_is_generic_tmpl = if g_gp_map.contains(f) || (g_cur_owner_tnode >= 1 && g_gp_map.contains(g_cur_owner_tnode - 1)) { 1 } else { 0 }
    g_cur_blk_depth = 0
    g_cur_arena_depth = 0
    g_arena_loc_marks.clear()
    g_chk_fn_has_velem = 0
    g_loop_starts.clear()

    g_cur_fn_is_main_or_test = if g_cur_mod == 0 && g_n_sym0[f] == SYM_MAIN { 1 } else { 0 }

    let ret_ty: i64 = g_n_i1[f]
    if ret_ty >= 0 { check_type_node(ret_ty) }
    g_cur_fn_ret_is_ref = if ret_ty >= 0 && g_n_kind[ret_ty] == NK_TY_REF { 1 } else { 0 }
    g_cur_fn_ret_is_mut_ref = if g_cur_fn_ret_is_ref != 0 && g_n_i0[ret_ty] != 0 { 1 } else { 0 }
    g_cur_fn_ret_ty_node = ret_ty
    g_cur_fn_ret_ty = chk_ty_from_type_node(ret_ty)
    g_cur_fn_ret_tnode = chk_tnode_from_type_node(ret_ty)
    g_cur_fn_ret_tup = chk_tup_from_type_node(ret_ty)
    g_cur_fn_ret_ity = chk_ity_from_type_node(ret_ty)
    g_cur_fn_ret_refine = chk_refine_from_type_node(ret_ty)

    g_cur_fn_effs.clear()
    g_active_with_effs.clear()
    let mark = g_loc_flags.len()
    let is_pub_fn = (g_n_i0[f] & (FN_PUB | FN_EXPORT)) != 0

    let n = ast_clen(f)
    var i: i64 = 0
    while i < n {
        let ch = ast_child(f, i)
        if g_n_kind[ch] == NK_PARAM {
            let psym: i64 = g_n_sym0[ch]
            var fl: i64 = LF_PARAM
            if g_n_i0[ch] == PM_MUT || g_n_i0[ch] == PM_TAKE { fl = fl | LF_MUT }
            if g_n_i0[ch] == PM_TAKE { fl = fl | LF_TAKE_PARAM }
            let pty: i64 = g_n_i1[ch]
            if pty >= 0 {
                check_type_node(pty)
                if g_n_kind[pty] == NK_TY_REF {
                    fl = fl | LF_REF
                    if g_n_i0[pty] != 0 { fl = fl | LF_MUT }
                }
            }
            var pt = chk_ty_from_type_node(pty)
            var ptn = chk_tname_from_type_node(pty)
            var ptnode = chk_tnode_from_type_node(pty)
            let ptup = chk_tup_from_type_node(pty)
            let pity = chk_ity_from_type_node(pty)
            let prefine = chk_refine_from_type_node(pty)
            if pity == ITY_U8 || pity == ITY_U16 || pity == ITY_U32 { fl = fl | LF_NONNEG }
            if g_n_i2[ch] != 0 && owner_sym > 0 {
                pt = TY_NAMED
                ptn = owner_sym
                ptnode = g_cur_owner_tnode
            }
            loc_push_full(psym, fl, 0, 0, 0, 0, pt, ptn, ptnode, ptup, pity, prefine)
            if prefine >= 0 {
                apply_dbm_guard_subst(g_n_i1[prefine], g_n_sym0[prefine], psym)
                if is_pub_fn || owner_sym > 0 {
                    g_refine_unproved.insert(prefine)
                    g_refine_unproved.insert(ch)
                }
            }
            if ptn == SYM_VEC {
                let pve = chk_vec_elem_ty_from_type(pty)
                if pve != TY_ANY {
                    g_loc_velem[g_loc_flags.len() - 1] = pve
                    g_chk_fn_has_velem = 1
                }
            }
        }
        i += 1
    }
    chk_setup_cur_fn_ret_prov(f)

    i = 0
    while i < n {
        let ch = ast_child(f, i)
        let ck: i64 = g_n_kind[ch]
        if ck == NK_CLAUSE_EFF {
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
        } else if ck == NK_CLAUSE_ENS {
            let ens_e: i64 = g_n_i0[ch]
            let emark = g_loc_flags.len()
            loc_push_full(
                CS_RESULT, 0, 0, 0, 0, 0,
                g_cur_fn_ret_ty, chk_tname_from_type_node(ret_ty),
                g_cur_fn_ret_tnode, g_cur_fn_ret_tup, g_cur_fn_ret_ity, g_cur_fn_ret_refine
            )
            let ety = check_expr(ens_e, false)
            loc_truncate(emark)
            if ety != TY_ANY && ety != TY_BOOL {
                diag_error(
                    "type_mismatch",
                    str.concat("`ensures` condition must be `bool`, found `", str.concat(chk_ty_label(ety), "`")),
                    g_n_start[ens_e], g_n_end[ens_e], ""
                )
            }
        }
        i += 1
    }

    let need_tail = if g_cur_fn_has_ens != 0 || g_cur_fn_ret_refine >= 0 { 1 } else { 0 }
    if (g_n_i0[f] & FN_EXPR_BODY) != 0 {
        g_chk_checking_tail = need_tail
        g_chk_in_ret_pos = if ret_ty >= 0 { 1 } else { 0 }
        let bt = check_expr(body, ret_ty < 0)
        g_chk_checking_tail = 0
        g_chk_in_ret_pos = 0
        let btn = g_chk_last_tn
        let btnode = g_chk_last_tnode
        let btup = g_chk_last_tup
        let bity = g_chk_last_ity
        let bprov = g_chk_last_prov
        let barena = g_chk_last_arena
        let bmut = g_chk_last_is_mut
        if ret_ty >= 0 {
            check_return_ownership_and_escape(body, bt, btn, btnode, btup, bprov, barena, bmut, g_n_start[body], g_n_end[body])
        }
        let pass_ty_node: i64 = if g_cur_fn_ret_refine >= 0 { -1 } else { ret_ty }
        chk_check_value_against_type(
            g_cur_fn_ret_ty, g_cur_fn_ret_tnode, g_cur_fn_ret_tup, g_cur_fn_ret_ity, pass_ty_node,
            bt, btnode, btup, bity, body, f,
            "return type mismatch: ", g_n_start[body], g_n_end[body]
        )
        if g_cur_fn_ret_refine >= 0 && ret_ty >= 0 {
            chk_check_int_lit_range_ty(ret_ty, body, g_n_start[body], g_n_end[body])
        }
    } else {
        g_chk_checking_tail = need_tail
        g_chk_in_ret_pos = if ret_ty >= 0 { 1 } else { 0 }
        let tt = check_block_with_void(body, ret_ty < 0)
        g_chk_checking_tail = 0
        g_chk_in_ret_pos = 0
        let ttn = g_chk_last_tn
        let ttnode = g_chk_last_tnode
        let ttup = g_chk_last_tup
        let tity = g_chk_last_ity
        let tprov = g_chk_last_prov
        let tarena = g_chk_last_arena
        let tmut = g_chk_last_is_mut
        let tail: i64 = g_n_i0[body]
        if tail >= 0 {
            if ret_ty >= 0 {
                check_return_ownership_and_escape(tail, tt, ttn, ttnode, ttup, tprov, tarena, tmut, g_n_start[tail], g_n_end[tail])
            }
            let pass_ty_node: i64 = if g_cur_fn_ret_refine >= 0 { -1 } else { ret_ty }
            chk_check_value_against_type(
                g_cur_fn_ret_ty, g_cur_fn_ret_tnode, g_cur_fn_ret_tup, g_cur_fn_ret_ity, pass_ty_node,
                tt, ttnode, ttup, tity, tail, f,
                "return type mismatch: ", g_n_start[tail], g_n_end[tail]
            )
            if g_cur_fn_ret_refine >= 0 && ret_ty >= 0 {
                chk_check_int_lit_range_ty(ret_ty, tail, g_n_start[tail], g_n_end[tail])
            }
        } else if need_tail != 0 && !expr_always_exits(body) {
            if g_cur_fn_has_ens != 0 { g_ens_unproved_fns.insert(f) }
            if g_cur_fn_ret_refine >= 0 {
                g_refine_unproved.insert(g_cur_fn_ret_refine)
                g_refine_unproved.insert(f)
            }
        }
    }
    loc_truncate(mark)
    g_cur_fn_node = -1
    g_cur_fn_has_ens = 0
    g_cur_fn_body = -1
    g_cur_fn_ret_is_ref = 0
    g_cur_fn_ret_is_mut_ref = 0
    g_cur_fn_ret_prov = 0
    g_cur_fn_ret_allows_static = 0
    g_cur_fn_ret_has_prov = 0
    g_cur_fn_is_drop = 0
    g_cur_fn_is_generic_tmpl = 0
    g_cur_fn_ret_ty_node = -1
    g_cur_fn_ret_tnode = 0
    g_cur_fn_ret_tup = 0
    g_cur_fn_ret_ity = 0
    g_cur_fn_ret_refine = -1
    g_cur_owner_sym = 0
    g_cur_owner_tnode = 0
    g_cur_blk_depth = 0
    g_cur_arena_depth = 0
    g_arena_loc_marks.clear()
    g_chk_checking_tail = 0
    g_chk_in_ret_pos = 0
    g_loop_starts.clear()
}

pub fn check_module(mod_node: i64) -> i64 {
    chk_init()
    let n = ast_clen(mod_node)
    // Pass 1: register top-level effects, type aliases, enum variant ambiguity, globals, drop/copy metadata, and impl methods
    var i: i64 = 0
    while i < n {
        let it = ast_child(mod_node, i)
        let k: i64 = g_n_kind[it]
        if k == NK_TYPE_ALIAS { g_chk_has_alias = 1 }
        else if k == NK_ENUM {
            let mid: i64 = g_n_mod[it]
            let nv = ast_clen(it)
            var has_pl = false
            var vi: i64 = 0
            while vi < nv {
                let vn = ast_child(it, vi)
                if g_n_i0[vn] > 0 { has_pl = true }
                let vsym: i64 = g_n_sym0[vn]
                let vk = (mid << 32) | (vsym & 0xFFFFFFFF)
                let prev = g_var_seen.get_or(vk, -1)
                if prev >= 0 && prev != it { g_var_ambig.insert(vk, 1) }
                else { g_var_seen.insert(vk, it) }
                vi += 1
            }
            if has_pl { g_enum_has_payload.insert(it) }
        }
        i += 1
    }
    i = 0
    while i < n {
        let it = ast_child(mod_node, i)
        let k: i64 = g_n_kind[it]
        let mid: i64 = g_n_mod[it]
        if k == NK_EFFECT {
            g_eff_map.insert(g_n_sym0[it], 1)
        } else if k == NK_CONST {
            let mk = (mid << 32) | (g_n_sym0[it] & 0xFFFFFFFF)
            g_global_mut.insert(mk, 1)
            let ty_n: i64 = g_n_i0[it]
            var cty = chk_ty_from_type_node(ty_n)
            if cty == TY_ANY { cty = chk_infer_expr_ty(g_n_i1[it]) }
            g_global_ty.insert(mk, cty)
            let ctn = chk_tname_from_type_node(ty_n)
            if ctn > 0 { g_global_tn.insert(mk, ctn) }
            let ctnode = chk_tnode_from_type_node(ty_n)
            if ctnode != TNODE_NONE { g_global_tnode.insert(mk, ctnode) }
            let ctup = chk_tup_from_type_node(ty_n)
            if ctup > 0 { g_global_tup.insert(mk, ctup) }
            let city = chk_ity_from_type_node(ty_n)
            if city != ITY_NONE { g_global_ity.insert(mk, city) }
        } else if k == NK_STATIC {
            let mk = (mid << 32) | (g_n_sym0[it] & 0xFFFFFFFF)
            g_global_mut.insert(mk, if g_n_i2[it] != 0 { 2 } else { 1 })
            let ty_n: i64 = g_n_i0[it]
            var sty = chk_ty_from_type_node(ty_n)
            if sty == TY_ANY { sty = chk_infer_expr_ty(g_n_i1[it]) }
            g_global_ty.insert(mk, sty)
            let stn = chk_tname_from_type_node(ty_n)
            if stn > 0 { g_global_tn.insert(mk, stn) }
            let stnode = chk_tnode_from_type_node(ty_n)
            if stnode != TNODE_NONE { g_global_tnode.insert(mk, stnode) }
            let stup = chk_tup_from_type_node(ty_n)
            if stup > 0 { g_global_tup.insert(mk, stup) }
            let sity = chk_ity_from_type_node(ty_n)
            if sity != ITY_NONE { g_global_ity.insert(mk, sity) }
        } else if k == NK_IMPL {
            let target_sym: i64 = g_n_sym0[it]
            let mn = ast_clen(it)
            var has_drop = false
            var j: i64 = 0
            while j < mn {
                let mf = ast_child(it, j)
                let msym: i64 = g_n_sym0[mf]
                if msym == SYM_DROP { has_drop = true }
                let pair = sym_concat_dot(target_sym, msym)
                g_impl_fn.insert((mid << 32) | (pair & 0xFFFFFFFF), mf)
                j += 1
            }
            if has_drop {
                let snode = mod_resolve_local_sym(mid, target_sym)
                if snode >= 0 && g_n_kind[snode] == NK_STRUCT {
                    g_struct_has_drop.insert(snode)
                }
            }
        }
        i += 1
    }

    // Pass 1.5: resolve and validate `copy struct` declarations (fixpoint for nested copy structs)
    var cp_iter: i64 = 0
    var cp_changed = true
    while cp_changed && cp_iter < 8 {
        cp_changed = false
        cp_iter += 1
        i = 0
        while i < n {
            let it = ast_child(mod_node, i)
            if g_n_kind[it] == NK_STRUCT && (g_n_i0[it] & STRUCT_COPY) != 0 && !g_struct_is_copy.contains(it) {
                if !g_struct_has_drop.contains(it) {
                    var all_copy = true
                    var fi: i64 = 0
                    while fi < ast_clen(it) {
                        if !chk_is_copy_type_node(g_n_i0[ast_child(it, fi)]) { all_copy = false; break }
                        fi += 1
                    }
                    if all_copy {
                        g_struct_is_copy.insert(it)
                        cp_changed = true
                    }
                }
            }
            i += 1
        }
    }
    i = 0
    while i < n {
        let it = ast_child(mod_node, i)
        let mid: i64 = g_n_mod[it]
        if g_n_kind[it] == NK_STRUCT && (g_n_i0[it] & STRUCT_COPY) != 0 && g_mod_from_gmeta[mid] == 0 {
            if g_struct_has_drop.contains(it) {
                diag_error(
                    "invalid_copy_struct",
                    str.concat("`copy struct ", str.concat(sym_str(g_n_sym0[it]), "` cannot implement `__drop`")),
                    g_n_start[it], g_n_end[it],
                    "remove `copy` or remove `fn __drop`"
                )
            } else if !g_struct_is_copy.contains(it) {
                diag_error(
                    "invalid_copy_struct",
                    str.concat("`copy struct ", str.concat(sym_str(g_n_sym0[it]), "` contains a non-copy field")),
                    g_n_start[it], g_n_end[it],
                    "every field of a `copy struct` must be a primitive, unit enum, or another `copy struct`"
                )
            }
        }
        i += 1
    }

    // Pass 2: check all function, impl method, struct/enum/alias/global type annotations, and test bodies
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
        } else if k == NK_ENUM && g_mod_from_gmeta[mid] == 0 {
            g_cur_mod = mid
            var vi: i64 = 0
            while vi < ast_clen(it) {
                let vn = ast_child(it, vi)
                var fi: i64 = 0
                while fi < ast_clen(vn) {
                    check_type_node(g_n_i0[ast_child(vn, fi)])
                    fi += 1
                }
                vi += 1
            }
        } else if k == NK_TYPE_ALIAS && g_mod_from_gmeta[mid] == 0 {
            g_cur_mod = mid
            check_type_node(g_n_i0[it])
        } else if (k == NK_CONST || k == NK_STATIC) && g_mod_from_gmeta[mid] == 0 {
            g_cur_mod = mid
            g_cur_fn_node = -1
            g_cur_fn_has_ens = 0
            g_cur_fn_is_main_or_test = 0
            g_cur_fn_effs.clear()
            g_active_with_effs.clear()
            let ty_n: i64 = g_n_i0[it]
            let init_e: i64 = g_n_i1[it]
            check_type_node(ty_n)
            if init_e >= 0 {
                let _ = check_expr(init_e, false)
                if ty_n >= 0 {
                    chk_check_int_lit_range_ty(ty_n, init_e, g_n_start[it], g_n_end[it])
                    let rty = chk_refine_from_type_node(ty_n)
                    if rty >= 0 {
                        chk_check_refinement(rty, init_e, it, "initializer: ")
                    }
                }
            }
        } else if k == NK_TEST {
            g_chk_fn_count += 1
            g_cur_mod = g_n_mod[it]
            g_cur_fn_node = -1
            g_cur_fn_has_ens = 0
            g_cur_fn_body = g_n_i0[it]
            g_chk_fn_has_velem = 0
            g_loop_starts.clear()
            g_cur_fn_is_main_or_test = 1
            g_cur_fn_ret_is_ref = 0
            g_cur_fn_ret_is_mut_ref = 0
            g_cur_fn_ret_prov = 0
            g_cur_fn_ret_allows_static = 0
            g_cur_fn_ret_has_prov = 0
            g_cur_fn_is_drop = 0
            g_cur_fn_is_generic_tmpl = 0
            g_cur_fn_ret_ty = TY_ANY
            g_cur_fn_ret_ty_node = -1
            g_cur_fn_ret_tnode = 0
            g_cur_fn_ret_tup = 0
            g_cur_fn_ret_ity = 0
            g_cur_fn_ret_refine = -1
            g_cur_owner_sym = 0
            g_cur_owner_tnode = 0
            g_cur_blk_depth = 0
            g_cur_arena_depth = 0
            g_arena_loc_marks.clear()
            g_chk_checking_tail = 0
            g_chk_in_ret_pos = 0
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
