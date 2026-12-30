// Lower the linked Grace AST into the native backend's typed MIR.
// Function signatures and layouts are indexed before lowering. A worklist
// visits only reachable bodies, including generated closures, runtime helpers
// and tests. Entry-block stack slots are promoted by the MIR optimizer.

use std.str
use std.math
use std.collections.{StrMap, Dict}
use compiler.ast.*
use compiler.mir.*
use compiler.mir_rpc.{mir_rpc_call, mir_rpc_register}
use compiler.native_std.*
use compiler.native_target.{NATIVE_WEB}
use compiler.parser.{g_link_platform}
use compiler.view_dsl.*
use compiler.value_kinds.{
    LK_SCALAR, LK_BOOL, LK_STR, LK_OWNED_STR, LK_VEC, LK_STACK_VEC,
    LK_BYTES, LK_STACK_BYTES, LK_ARENA, LK_HASHMAP, LK_HASHSET,
    LK_STRMAP, LK_BITSET, LK_DEQUE, LK_HEAP, LK_SB, LK_STRVEC,
    LK_HTML, LK_UINODE, LK_HTTP, LK_JSON, LK_RNG, LK_ATOMIC, LK_FLOAT,
    LK_JSON_BUILDER, LK_DICT, LK_REGEX, LK_CLI, LK_HTTP_REQ, LK_HTTP_RESP,
    LK_HTTP_CLIENT_RESP, LK_FN, LK_TUPLE, LK_FLAT_VEC, LK_STACK_FLAT_VEC,
    LK_EVENT_LOOP, LK_MUTEX, LK_STRUCT_DROP,
    LK_U8X16, LK_U8X32, LK_I32X4, LK_I32X8, LK_I32X16, LK_I64X2, LK_I64X4,
    LK_F32X4, LK_F32X8, LK_F32X16, LK_F64X2, LK_F64X4,
    LK_M8X16, LK_M8X32, LK_M32X4, LK_M32X8, LK_M32X16, LK_M64X2, LK_M64X4,
    LK_UI_APP, LK_UI_WINDOW, LK_UI_SIGNAL, LK_UI_STR_SIGNAL, LK_UI_CANVAS,
    LK_UI_EVENT, LK_UI_COLOR, LK_UI_STYLE, LK_UI_ROUTER, LK_UI_ROUTE, LK_UI_ROUTE_CTX,
    lk_is_bytes, lk_is_vec, lk_is_flat_vec, lk_is_any_vec, lk_is_str,
    lk_is_simd_vec, lk_is_simd_mask, lk_is_simd, lk_is_simd_float, lk_is_simd_unsigned,
    lk_simd_lanes, lk_simd_elem_bytes, lk_simd_byte_width, lk_simd_mask_of,
    lk_simd_from_name, lk_from_type_name, rt_static_ctor_kind, rt_return_kind,
    simd_method_ret_kind, str_owned_method,
}

// ===========================================================================
// 1. Field Storage Tags
// ===========================================================================

const FT_I64: i64  = 0
const FT_U8: i64   = 1
const FT_I8: i64   = 2
const FT_U16: i64  = 3
const FT_I16: i64  = 4
const FT_U32: i64  = 5
const FT_I32: i64  = 6
const FT_U64: i64  = 7
const FT_F32: i64  = 8
const FT_F64: i64  = 9
const FT_BOOL: i64 = 10

// ===========================================================================
// 2. Global Frontend Lowering State Tables
// ===========================================================================

static mut g_ml_inited: i64        = 0
static mut g_ml_checked_arith: i64 = 0
static mut g_ml_elided_bounds: i64 = 0
static mut g_ml_elided_div0: i64   = 0
pub static mut g_ml_cur_mod: i64       = 0
static mut g_ml_helper_id: i64     = 0

// Module-level symbol & type metadata
static mut g_ml_const_i64: StrMap      = 0
static mut g_ml_const_str_idx: StrMap  = 0
static mut g_ml_const_str_val: StrVec  = 0
static mut g_ml_static_kind: StrMap    = 0
static mut g_ml_static_mty: StrMap     = 0
static mut g_ml_static_decl: StrMap    = 0
static mut g_ml_static_stype: Dict     = 0
static mut g_ml_static_velem: Dict     = 0

static mut g_ml_ui_methods: StrMap     = 0
static mut g_ml_ui_owned: StrMap       = 0
static mut g_ml_exports: StrVec        = 0
static mut g_ml_fn_ret_kind: StrMap    = 0
static mut g_ml_fn_ret_mtys: StrMap     = 0
static mut g_ml_fn_ret_stype: Dict     = 0
static mut g_ml_fn_ret_tkinds: Dict    = 0
static mut g_ml_fn_ret_velem: Dict     = 0
static mut g_ml_fn_param_mtys: Dict    = 0
static mut g_ml_fn_param_count: StrMap = 0
static mut g_ml_fn_ref_mask: StrMap    = 0
static mut g_ml_fn_ret_is_ref: StrMap  = 0
static mut g_ml_fn_thunk_gid: StrMap   = 0
static mut g_ml_fn_thunk_fid: StrMap   = 0
static mut g_ml_throwing_fns: StrMap   = 0
static mut g_ml_tail_fns: StrMap       = 0
static mut g_ml_defined_fns: StrMap    = 0

// `extern "C"` declarations
static mut g_ml_ext_fn_ret_lk: StrMap  = 0 // name -> LK_*

// Struct layout tables
static mut g_ml_struct_fidx: StrMap    = 0
static mut g_ml_struct_foff: StrMap    = 0
static mut g_ml_struct_ftag: StrMap    = 0
static mut g_ml_struct_fkind: StrMap   = 0
static mut g_ml_struct_fstype: Dict    = 0
static mut g_ml_struct_fvelem: Dict    = 0
static mut g_ml_struct_flen: StrMap    = 0
static mut g_ml_struct_size: StrMap    = 0
static mut g_ml_struct_align: StrMap   = 0

// Enum metadata tables
static mut g_ml_enum_niche: StrMap     = 0
static mut g_ml_enum_names: StrVec     = 0
static mut g_ml_var_enum: StrMap       = 0
static mut g_ml_var_tag: StrMap        = 0
static mut g_ml_var_arity: StrMap      = 0
static mut g_ml_var_fb_enum: StrMap    = 0

// Current function lowering cursor
static mut g_ml_fid: i64               = -1
static mut g_ml_entry_bb: i64          = -1
pub static mut g_ml_cur_bb: i64            = -1
static mut g_ml_alloca_anchor: i64     = -1
static mut g_ml_terminated: i64        = 0
static mut g_ml_has_call: i64          = 0
static mut g_ml_fn_throws: i64         = 0
static mut g_ml_fn_ret_lk: i64         = 0
static mut g_ml_fn_ret_mty: i64        = 1
static mut g_ml_fn_ret_is_ref_cur: i64 = 0
static mut g_ml_want_raw_ref: i64      = 0
static mut g_ml_fn_name: str           = ""
static mut g_ml_arena_depth: i64       = 0
static mut g_ml_hint_p0: i64           = 0
static mut g_ml_hint_p1: i64           = 0
static mut g_ml_hint_s1: str           = ""

// Per-function lexical locals stack (parallel SoA arrays, O(1) push/truncate)
static mut g_ml_loc_name: StrVec       = 0
static mut g_ml_loc_slot: Vec[i64]     = 0 // MOP_ALLOCA vreg
static mut g_ml_loc_kind: Vec[i64]     = 0 // LK_*
static mut g_ml_loc_mty: Vec[i64]      = 0 // MT_*
static mut g_ml_loc_vsub: Vec[i64]     = 0 // VSUB_* (for SIMD)
static mut g_ml_loc_stype: StrVec      = 0
static mut g_ml_loc_tkinds: StrVec     = 0
static mut g_ml_loc_velem: StrVec      = 0
static mut g_ml_loc_is_ptr: Vec[i64]   = 0 // 1 if slot holds ptr-to-target (ref / mut scalar)
static mut g_ml_loc_base: i64          = 0

// Per-function RAII drop stack
static mut g_ml_drop_name: StrVec      = 0
static mut g_ml_drop_kind: Vec[i64]    = 0
static mut g_ml_drop_slot: Vec[i64]    = 0
static mut g_ml_drop_sfn: StrVec       = 0
static mut g_ml_drop_base: i64         = 0

// Per-function `defer` / `errdefer` LIFO stack
static mut g_ml_defer_expr: Vec[i64]   = 0
static mut g_ml_defer_is_err: Vec[i64] = 0
static mut g_ml_defer_base: i64        = 0

// Per-function loop stack for `break` (with optional value) & `continue`
static mut g_ml_loop_cont: Vec[i64]     = 0
static mut g_ml_loop_exit: Vec[i64]     = 0
static mut g_ml_loop_rslot: Vec[i64]    = 0
static mut g_ml_loop_rmty: Vec[i64]     = 0
static mut g_ml_loop_broke: Vec[i64]    = 0
static mut g_ml_loop_cont_hit: Vec[i64] = 0
static mut g_ml_loop_dmark: Vec[i64]    = 0
static mut g_ml_loop_defmark: Vec[i64]  = 0

// Per-function `catch` handler stack
static mut g_ml_catch_bb: Vec[i64]      = 0
static mut g_ml_catch_eslot: Vec[i64]   = 0
static mut g_ml_catch_dmark: Vec[i64]   = 0
static mut g_ml_catch_defmark: Vec[i64] = 0
// The catch payload occupies a word, with its source type supplied by the
// callee's throws declaration. A missing declaration is represented by -1.
const ML_NO_THROW: i64 = -2
static mut g_ml_catch_type: Vec[i64]    = 0

// Escaped/returned local names (suppresses stack-unboxing & RAII drop)
static mut g_ml_ret_vars: StrMap        = 0

// Auxiliary return channels
static mut g_ml_infer_owned: i64        = 0
static mut g_ml_idx_is_byte: i64        = 0
static mut g_ml_su_kind: i64            = 0
static mut g_ml_su_velem: str           = ""

pub fn mir_lower_elided_bounds() -> i64 { g_ml_elided_bounds }
pub fn mir_lower_elided_div0() -> i64 { g_ml_elided_div0 }

fn ml_init() {
    g_ml_cur_mod = 0
    g_ml_elided_bounds = 0
    g_ml_elided_div0 = 0
    g_ml_helper_id = 0
    g_ml_fid = -1
    g_ml_entry_bb = -1
    g_ml_cur_bb = -1
    g_ml_alloca_anchor = -1
    g_ml_terminated = 0
    g_ml_has_call = 0
    g_ml_fn_throws = 0
    g_ml_fn_ret_lk = LK_SCALAR
    g_ml_fn_ret_mty = MT_I64
    g_ml_fn_ret_is_ref_cur = 0
    g_ml_want_raw_ref = 0
    g_ml_fn_name = ""
    g_ml_arena_depth = 0
    g_ml_loc_base = 0
    g_ml_drop_base = 0
    g_ml_defer_base = 0
    g_ml_hint_p0 = 0
    g_ml_hint_p1 = 0
    g_ml_hint_s1 = ""
    g_ml_infer_owned = 0
    g_ml_idx_is_byte = 0
    g_ml_su_kind = 0
    g_ml_su_velem = ""

    if g_ml_inited == 1 {
        g_ml_const_i64.clear()
        g_ml_const_str_idx.clear()
        g_ml_const_str_val.clear()
        g_ml_static_kind.clear()
        g_ml_static_mty.clear()
        g_ml_static_decl.clear()
        g_ml_static_stype.clear()
        g_ml_static_velem.clear()
        g_ml_ui_methods.clear()
        g_ml_ui_owned.clear()
        g_ml_exports.clear()
        g_ml_fn_ret_kind.clear()
        g_ml_fn_ret_mtys.clear()
        g_ml_fn_ret_stype.clear()
        g_ml_fn_ret_tkinds.clear()
        g_ml_fn_ret_velem.clear()
        g_ml_fn_param_mtys.clear()
        g_ml_fn_param_count.clear()
        g_ml_fn_ref_mask.clear()
        g_ml_fn_ret_is_ref.clear()
        g_ml_fn_thunk_gid.clear()
        g_ml_fn_thunk_fid.clear()
        g_ml_throwing_fns.clear()
        g_ml_tail_fns.clear()
        g_ml_defined_fns.clear()
        g_ml_ext_fn_ret_lk.clear()
        g_ml_struct_fidx.clear()
        g_ml_struct_foff.clear()
        g_ml_struct_ftag.clear()
        g_ml_struct_fkind.clear()
        g_ml_struct_fstype.clear()
        g_ml_struct_fvelem.clear()
        g_ml_struct_flen.clear()
        g_ml_struct_size.clear()
        g_ml_struct_align.clear()
        g_ml_enum_niche.clear()
        g_ml_enum_names.clear()
        g_ml_var_enum.clear()
        g_ml_var_tag.clear()
        g_ml_var_arity.clear()
        g_ml_var_fb_enum.clear()
        g_ml_loc_name.clear()
        g_ml_loc_slot.clear()
        g_ml_loc_kind.clear()
        g_ml_loc_mty.clear()
        g_ml_loc_vsub.clear()
        g_ml_loc_stype.clear()
        g_ml_loc_tkinds.clear()
        g_ml_loc_velem.clear()
        g_ml_loc_is_ptr.clear()
        g_ml_drop_name.clear()
        g_ml_drop_kind.clear()
        g_ml_drop_slot.clear()
        g_ml_drop_sfn.clear()
        g_ml_defer_expr.clear()
        g_ml_defer_is_err.clear()
        g_ml_loop_cont.clear()
        g_ml_loop_exit.clear()
        g_ml_loop_rslot.clear()
        g_ml_loop_rmty.clear()
        g_ml_loop_broke.clear()
        g_ml_loop_cont_hit.clear()
        g_ml_loop_dmark.clear()
        g_ml_loop_defmark.clear()
        g_ml_catch_bb.clear()
        g_ml_catch_eslot.clear()
        g_ml_catch_dmark.clear()
        g_ml_catch_defmark.clear()
        g_ml_catch_type.clear()
        g_ml_ret_vars.clear()
        return
    }

    g_ml_const_i64      = StrMap.with_capacity(256)
    g_ml_const_str_idx  = StrMap.with_capacity(64)
    g_ml_const_str_val  = StrVec.with_capacity(64)
    g_ml_static_kind    = StrMap.with_capacity(128)
    g_ml_static_mty     = StrMap.with_capacity(128)
    g_ml_static_decl    = StrMap.with_capacity(128)
    g_ml_static_stype   = Dict.with_capacity(64)
    g_ml_static_velem   = Dict.with_capacity(64)
    g_ml_ui_methods     = StrMap.with_capacity(32)
    g_ml_ui_owned       = StrMap.with_capacity(32)
    g_ml_exports        = StrVec.with_capacity(16)
    g_ml_fn_ret_kind    = StrMap.with_capacity(512)
    g_ml_fn_ret_mtys    = StrMap.with_capacity(512)
    g_ml_fn_ret_stype   = Dict.with_capacity(128)
    g_ml_fn_ret_tkinds  = Dict.with_capacity(64)
    g_ml_fn_ret_velem   = Dict.with_capacity(64)
    g_ml_fn_param_mtys  = Dict.with_capacity(512)
    g_ml_fn_param_count = StrMap.with_capacity(512)
    g_ml_fn_ref_mask    = StrMap.with_capacity(64)
    g_ml_fn_ret_is_ref  = StrMap.with_capacity(32)
    g_ml_fn_thunk_gid   = StrMap.with_capacity(64)
    g_ml_fn_thunk_fid   = StrMap.with_capacity(64)
    g_ml_throwing_fns   = StrMap.with_capacity(32)
    g_ml_tail_fns       = StrMap.with_capacity(32)
    g_ml_defined_fns    = StrMap.with_capacity(512)
    g_ml_ext_fn_ret_lk  = StrMap.with_capacity(64)
    g_ml_struct_fidx    = StrMap.with_capacity(128)
    g_ml_struct_foff    = StrMap.with_capacity(128)
    g_ml_struct_ftag    = StrMap.with_capacity(128)
    g_ml_struct_fkind   = StrMap.with_capacity(128)
    g_ml_struct_fstype  = Dict.with_capacity(64)
    g_ml_struct_fvelem  = Dict.with_capacity(64)
    g_ml_struct_flen    = StrMap.with_capacity(64)
    g_ml_struct_size    = StrMap.with_capacity(64)
    g_ml_struct_align   = StrMap.with_capacity(64)
    g_ml_enum_niche     = StrMap.with_capacity(32)
    g_ml_enum_names     = StrVec.with_capacity(32)
    g_ml_var_enum       = StrMap.with_capacity(64)
    g_ml_var_tag        = StrMap.with_capacity(64)
    g_ml_var_arity      = StrMap.with_capacity(64)
    g_ml_var_fb_enum    = StrMap.with_capacity(64)
    g_ml_loc_name       = StrVec.with_capacity(128)
    g_ml_loc_slot       = Vec[i64].with_capacity(128)
    g_ml_loc_kind       = Vec[i64].with_capacity(128)
    g_ml_loc_mty        = Vec[i64].with_capacity(128)
    g_ml_loc_vsub       = Vec[i64].with_capacity(128)
    g_ml_loc_stype      = StrVec.with_capacity(128)
    g_ml_loc_tkinds     = StrVec.with_capacity(128)
    g_ml_loc_velem      = StrVec.with_capacity(128)
    g_ml_loc_is_ptr     = Vec[i64].with_capacity(128)
    g_ml_drop_name      = StrVec.with_capacity(128)
    g_ml_drop_kind      = Vec[i64].with_capacity(128)
    g_ml_drop_slot      = Vec[i64].with_capacity(128)
    g_ml_drop_sfn       = StrVec.with_capacity(128)
    g_ml_defer_expr     = Vec[i64].with_capacity(32)
    g_ml_defer_is_err   = Vec[i64].with_capacity(32)
    g_ml_loop_cont      = Vec[i64].with_capacity(16)
    g_ml_loop_exit      = Vec[i64].with_capacity(16)
    g_ml_loop_rslot     = Vec[i64].with_capacity(16)
    g_ml_loop_rmty      = Vec[i64].with_capacity(16)
    g_ml_loop_broke     = Vec[i64].with_capacity(16)
    g_ml_loop_cont_hit  = Vec[i64].with_capacity(16)
    g_ml_loop_dmark     = Vec[i64].with_capacity(16)
    g_ml_loop_defmark   = Vec[i64].with_capacity(16)
    g_ml_catch_bb       = Vec[i64].with_capacity(16)
    g_ml_catch_eslot    = Vec[i64].with_capacity(16)
    g_ml_catch_dmark    = Vec[i64].with_capacity(16)
    g_ml_catch_defmark  = Vec[i64].with_capacity(16)
    g_ml_catch_type     = Vec[i64].with_capacity(16)
    g_ml_ret_vars       = StrMap.with_capacity(64)
    g_ml_inited         = 1
}

// ===========================================================================
// 3. MIR Type, SIMD Sub-Kind, Drop & Width Mapping Helpers
// ===========================================================================

fn ml_lk_to_vsub(lk: i64) -> i64 {
    if ml_is_pair(lk) { return ML_PAIR }
    if lk == LK_U8X16 || lk == LK_M8X16 { return VSUB_U8X16 }
    if lk == LK_U8X32 || lk == LK_M8X32 { return VSUB_U8X32 }
    if lk == LK_I32X4 || lk == LK_M32X4 { return VSUB_I32X4 }
    if lk == LK_I32X8 || lk == LK_M32X8 || lk == LK_I32X16 || lk == LK_M32X16 { return VSUB_I32X8 }
    if lk == LK_I64X2 || lk == LK_M64X2 { return VSUB_I64X2 }
    if lk == LK_I64X4 || lk == LK_M64X4 { return VSUB_I64X4 }
    if lk == LK_F32X4 { return VSUB_F32X4 }
    if lk == LK_F32X8 || lk == LK_F32X16 { return VSUB_F32X8 }
    if lk == LK_F64X2 { return VSUB_F64X2 }
    if lk == LK_F64X4 { return VSUB_F64X4 }
    VSUB_I64X2
}

fn ml_lk_to_mty(lk: i64) -> i64 {
    if ml_is_pair(lk) { return MT_PTR }
    if lk == LK_FLOAT { return MT_F64 }
    if lk == LK_BOOL { return MT_BOOL }
    if lk == LK_U8X16 || lk == LK_I32X4 || lk == LK_I64X2 || lk == LK_F32X4 || lk == LK_F64X2 ||
        lk == LK_M8X16 || lk == LK_M32X4 || lk == LK_M64X2
    {
        return MT_V128
    }
    if lk == LK_U8X32 || lk == LK_I32X8 || lk == LK_I32X16 || lk == LK_I64X4 ||
        lk == LK_F32X8 || lk == LK_F32X16 || lk == LK_F64X4 ||
        lk == LK_M8X32 || lk == LK_M32X8 || lk == LK_M32X16 || lk == LK_M64X4
    {
        return MT_V256
    }
    if lk == LK_STR || lk == LK_OWNED_STR || lk_is_any_vec(lk) || lk_is_bytes(lk) ||
        lk == LK_ARENA || lk == LK_HASHMAP || lk == LK_HASHSET || lk == LK_STRMAP ||
        lk == LK_BITSET || lk == LK_DEQUE || lk == LK_HEAP || lk == LK_SB ||
        lk == LK_STRVEC || lk == LK_HTML || lk == LK_UINODE || lk == LK_HTTP ||
        lk == LK_JSON || lk == LK_RNG || lk == LK_ATOMIC || lk == LK_MUTEX ||
        lk == LK_JSON_BUILDER || lk == LK_DICT || lk == LK_REGEX || lk == LK_CLI ||
        lk == LK_HTTP_REQ || lk == LK_HTTP_RESP || lk == LK_HTTP_CLIENT_RESP ||
        lk == LK_FN || lk == LK_TUPLE || lk == LK_EVENT_LOOP ||
        (lk >= LK_UI_APP && lk <= LK_UI_ROUTE_CTX)
    {
        return MT_PTR
    }
    MT_I64
}

fn ml_type_node_to_mty(ty: i64) -> i64 {
    if ty < 0 { return MT_VOID }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_UNIT || k == NK_TY_NEVER { return MT_VOID }
    if k == NK_TY_REF { return MT_PTR }
    if k == NK_TY_FN || k == NK_TY_TUPLE || k == NK_TY_SLICE { return MT_PTR }
    if k == NK_TY_REFINED { return ml_type_node_to_mty(g_n_i0[ty]) }
    if k == NK_TY_PATH {
        let last = g_n_s1.get(ty)
        if str.eq(last, "f64") { return MT_F64 }
        if str.eq(last, "f32") { return MT_F32 }
        if str.eq(last, "bool") { return MT_BOOL }
        let lk = lk_from_type_name(last)
        if lk != LK_SCALAR { return ml_lk_to_mty(lk) }
        let st = ml_resolve_type_struct_in(ty, g_ml_cur_mod)
        if str.len(st) > 0 { return MT_PTR }
    }
    MT_I64
}

fn ml_mty_to_mw(mty: i64) -> i64 {
    if mty == MT_F64 { return MW_F64 }
    if mty == MT_F32 { return MW_F32 }
    if mty == MT_V128 { return MW_V128 }
    if mty == MT_V256 { return MW_V256 }
    MW_I64
}

fn ml_ftag_to_mw(ft: i64) -> i64 {
    if ft == FT_U8 || ft == FT_BOOL { return MW_U8 }
    if ft == FT_I8 { return MW_I8 }
    if ft == FT_U16 { return MW_U16 }
    if ft == FT_I16 { return MW_I16 }
    if ft == FT_U32 { return MW_U32 }
    if ft == FT_I32 { return MW_I32 }
    if ft == FT_F32 { return MW_F32 }
    if ft == FT_F64 { return MW_F64 }
    MW_I64
}

fn ml_drop_sym(k: i64) -> str {
    if k == LK_OWNED_STR        { return "grace_str_free" }
    if k == LK_VEC              { return "grace_vec_free" }
    if k == LK_STACK_VEC        { return "grace_vec_drop_buf" }
    if k == LK_FLAT_VEC         { return "grace_bytes_free" }
    if k == LK_STACK_FLAT_VEC   { return "grace_bytes_drop_buf" }
    if k == LK_BYTES            { return "grace_bytes_free" }
    if k == LK_STACK_BYTES      { return "grace_bytes_drop_buf" }
    if k == LK_ARENA            { return "grace_arena_free" }
    if k == LK_HASHMAP          { return "grace_map_free" }
    if k == LK_HASHSET          { return "grace_set_free" }
    if k == LK_STRMAP           { return "grace_strmap_free" }
    if k == LK_BITSET           { return "grace_bitset_free" }
    if k == LK_DEQUE            { return "grace_deque_free" }
    if k == LK_HEAP             { return "grace_heap_free" }
    if k == LK_SB               { return "grace_sb_free" }
    if k == LK_STRVEC           { return "grace_strvec_free" }
    if k == LK_HTML             { return "grace_html_free" }
    if k == LK_UINODE           { return "grace_ui_free" }
    if k == LK_HTTP             { return "grace_http_free" }
    if k == LK_JSON             { return "grace_json_free" }
    if k == LK_RNG              { return "grace_rng_free" }
    if k == LK_ATOMIC           { return "grace_atomic_free" }
    if k == LK_MUTEX            { return "grace_mutex_free" }
    if k == LK_JSON_BUILDER     { return "grace_jb_free" }
    if k == LK_DICT             { return "grace_dict_free" }
    if k == LK_REGEX            { return "grace_regex_free" }
    if k == LK_CLI              { return "grace_cli_free" }
    if k == LK_HTTP_RESP        { return "grace_http_resp_free" }
    if k == LK_HTTP_CLIENT_RESP { return "grace_http_cresp_free" }
    if k == LK_EVENT_LOOP       { return "grace_evloop_free" }
    ""
}

// ===========================================================================
// 4. Low-Level MIR Emission, Entry-Block Allocas & Type Coercion Helpers
// ===========================================================================

fn ml_switch_bb(bb: i64) {
    g_ml_cur_bb = bb
    g_ml_terminated = 0
}

pub fn ml_const_i64(mut m: MirMod, val: i64) -> i64 {
    let v = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CONST_I64, MT_I64, 0, v, -1, -1, -1, val)
    v
}

fn ml_const_bool(mut m: MirMod, val: i64) -> i64 {
    let v = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CONST_I64, MT_BOOL, 0, v, -1, -1, -1, if val != 0 { 1 } else { 0 })
    v
}

fn ml_const_f64_bits(mut m: MirMod, bits: i64) -> i64 {
    let v = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CONST_F64, MT_F64, 0, v, -1, -1, -1, bits)
    v
}

pub fn ml_const_str(mut m: MirMod, s: str) -> i64 {
    let ro = mir_intern_str(mut m, s)
    let v = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CONST_STR, MT_PTR, 0, v, -1, -1, -1, ro)
    v
}

// Only materialize a static and its initializer when emitting a reference.
// In particular a server-only global cannot put its bytes into a web image.
fn ml_static_id(mut m: MirMod, sym: str) -> i64 {
    let decl = g_ml_static_decl.get_or(sym, -1)
    if decl < 0 { return -1 }
    let gid = m.glob_name_map.get_or(sym, -1)
    if gid >= 0 { return gid }
    let init = g_n_i1[decl]
    if init >= 0 && (g_n_kind[init] == NK_LIT_STR || g_n_kind[init] == NK_LIT_CSTR) {
        let ro = mir_intern_str(mut m, g_n_s0.get(init))
        return mir_add_global_ro(mut m, sym, 8, ro)
    }
    let saved = g_ml_cur_mod
    g_ml_cur_mod = g_n_mod[decl]
    let value = ml_eval_const_i64(init)
    g_ml_cur_mod = saved
    mir_add_global(mut m, sym, 8, value)
}

fn ml_const_global(mut m: MirMod, gid: i64) -> i64 {
    let v = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CONST_GLOBAL, MT_PTR, 0, v, -1, -1, -1, gid)
    v
}

pub fn ml_const_fn(mut m: MirMod, fid: i64) -> i64 {
    let v = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CONST_FN, MT_PTR, 0, v, -1, -1, -1, fid)
    v
}

/// Allocates a stack slot hoisted into `g_ml_entry_bb` (immediately after `MOP_ARG`s
/// and prior allocas) so it dominates every block and `mir_mem2reg` promotes it cleanly.
fn ml_alloc_slot(mut m: MirMod, size: i64, align: i64) -> i64 {
    let v = mir_new_vreg(mut m, MT_PTR)
    var iid: i64 = -1
    if g_ml_alloca_anchor >= 0 {
        iid = mir_emit_after(mut m, g_ml_alloca_anchor, MOP_ALLOCA, MT_PTR, align, v, -1, -1, -1, size)
    } else if m.bb_first[g_ml_entry_bb] >= 0 {
        iid = mir_emit_before(mut m, m.bb_first[g_ml_entry_bb], MOP_ALLOCA, MT_PTR, align, v, -1, -1, -1, size)
    } else {
        iid = mir_emit(mut m, g_ml_entry_bb, MOP_ALLOCA, MT_PTR, align, v, -1, -1, -1, size)
    }
    g_ml_alloca_anchor = iid
    v
}

fn ml_alloc_typed_slot(mut m: MirMod, mty: i64) -> i64 {
    if mty == MT_V256 { return ml_alloc_slot(mut m, 32, 32) }
    if mty == MT_V128 { return ml_alloc_slot(mut m, 16, 16) }
    if mty == MT_F32 { return ml_alloc_slot(mut m, 4, 4) }
    ml_alloc_slot(mut m, 8, 8)
}

fn ml_zero_val(mut m: MirMod, mty: i64, vsub: i64) -> i64 {
    if mty == MT_F64 { return ml_const_f64_bits(mut m, 0) }
    if mty == MT_F32 {
        let z = ml_const_i64(mut m, 0)
        let r = mir_new_vreg(mut m, MT_F32)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BITS_TO_F32, MT_F32, 0, r, z, -1, -1, 0)
        return r
    }
    if mty == MT_V128 || mty == MT_V256 {
        let is_f = vsub == VSUB_F32X4 || vsub == VSUB_F32X8 || vsub == VSUB_F64X2 || vsub == VSUB_F64X4
        var sc: i64 = -1
        if vsub == VSUB_F32X4 || vsub == VSUB_F32X8 {
            let zi = ml_const_i64(mut m, 0)
            sc = mir_new_vreg(mut m, MT_F32)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BITS_TO_F32, MT_F32, 0, sc, zi, -1, -1, 0)
        } else if is_f {
            sc = ml_const_f64_bits(mut m, 0)
        } else {
            sc = ml_const_i64(mut m, 0)
        }
        let r = mir_new_vreg(mut m, mty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSPLAT, mty, vsub, r, sc, -1, -1, 0)
        return r
    }
    if mty == MT_BOOL { return ml_const_bool(mut m, 0) }
    if mty == MT_PTR {
        let v = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CONST_I64, MT_PTR, 0, v, -1, -1, -1, 0)
        return v
    }
    ml_const_i64(mut m, 0)
}

/// Coerces SSA value `v` to the requested MIR type `want_ty` with exact bitcasts/conversions.
pub fn ml_ensure_ty(mut m: MirMod, v: i64, want_ty: i64) -> i64 {
    if want_ty == MT_VOID { return -1 }
    if v < 0 { return ml_zero_val(mut m, want_ty, VSUB_I64X2) }
    let got = m.vreg_ty[v]
    if got == want_ty { return v }
    if got == MT_F64 && want_ty == MT_I64 {
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_BITS, MT_I64, 0, r, v, -1, -1, 0)
        return r
    }
    if got == MT_I64 && want_ty == MT_F64 {
        let r = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BITS_TO_F64, MT_F64, 0, r, v, -1, -1, 0)
        return r
    }
    if got == MT_F32 && want_ty == MT_F64 {
        let r = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F32_TO_F64, MT_F64, 0, r, v, -1, -1, 0)
        return r
    }
    if got == MT_F64 && want_ty == MT_F32 {
        let r = mir_new_vreg(mut m, MT_F32)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_F32, MT_F32, 0, r, v, -1, -1, 0)
        return r
    }
    if got == MT_F32 && want_ty == MT_I64 {
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F32_TO_BITS, MT_I64, 0, r, v, -1, -1, 0)
        return r
    }
    if got == MT_I64 && want_ty == MT_F32 {
        let r = mir_new_vreg(mut m, MT_F32)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BITS_TO_F32, MT_F32, 0, r, v, -1, -1, 0)
        return r
    }
    if got == MT_F64 && want_ty == MT_PTR {
        let b = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_BITS, MT_I64, 0, b, v, -1, -1, 0)
        let r = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_COPY, MT_PTR, 0, r, b, -1, -1, 0)
        return r
    }
    if mir_ty_is_int(got) && want_ty == MT_BOOL {
        let z = ml_const_i64(mut m, 0)
        let r = mir_new_vreg(mut m, MT_BOOL)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_NE, r, v, z, -1, 0)
        return r
    }
    if mir_ty_is_int(got) && mir_ty_is_int(want_ty) {
        let r = mir_new_vreg(mut m, want_ty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_COPY, want_ty, 0, r, v, -1, -1, 0)
        return r
    }
    v
}

fn ml_to_bool(mut m: MirMod, v: i64) -> i64 {
    if v < 0 { return ml_const_bool(mut m, 0) }
    if m.vreg_ty[v] == MT_BOOL { return v }
    let iv = ml_ensure_ty(mut m, v, MT_I64)
    let z = ml_const_i64(mut m, 0)
    let b = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_NE, b, iv, z, -1, 0)
    b
}

pub fn ml_to_f64_numeric(mut m: MirMod, v: i64, lk: i64) -> i64 {
    if v < 0 { return ml_const_f64_bits(mut m, 0) }
    let gt = m.vreg_ty[v]
    if gt == MT_F64 { return v }
    if gt == MT_F32 {
        let r = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F32_TO_F64, MT_F64, 0, r, v, -1, -1, 0)
        return r
    }
    if lk == LK_FLOAT {
        return ml_ensure_ty(mut m, v, MT_F64)
    }
    let iv = ml_ensure_ty(mut m, v, MT_I64)
    let r = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_I64_TO_F64, MT_F64, 0, r, iv, -1, -1, 0)
    r
}

fn ml_store_slot(mut m: MirMod, slot: i64, mty: i64, vsub: i64, val: i64) {
    if g_ml_terminated != 0 { return }
    if vsub == ML_PAIR { ml_pair_copy(mut m, slot, val); return }
    if mty == MT_V128 || mty == MT_V256 {
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSTORE, MT_VOID, vsub, -1, slot, val, -1, 0)
        return
    }
    let cv = ml_ensure_ty(mut m, val, mty)
    let mw = ml_mty_to_mw(mty)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, mw, -1, slot, cv, -1, 0)
}

fn ml_load_slot(mut m: MirMod, slot: i64, mty: i64, vsub: i64) -> i64 {
    if vsub == ML_PAIR { return slot }
    if mty == MT_V128 || mty == MT_V256 {
        let r = mir_new_vreg(mut m, mty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VLOAD, mty, vsub, r, slot, -1, -1, 0)
        return r
    }
    let mw = ml_mty_to_mw(mty)
    let r = mir_new_vreg(mut m, mty)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, mty, mw, r, slot, -1, -1, 0)
    r
}

fn ml_emit_jmp(mut m: MirMod, target_bb: i64) {
    if g_ml_terminated != 0 { return }
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, target_bb)
    g_ml_terminated = 1
}

fn ml_emit_br(mut m: MirMod, cond: i64, true_bb: i64, false_bb: i64) {
    if g_ml_terminated != 0 { return }
    let cb = ml_to_bool(mut m, cond)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BR, MT_VOID, 0, -1, cb, true_bb, false_bb, 0)
    g_ml_terminated = 1
}

fn ml_emit_br_icmp(mut m: MirMod, cc: i64, lhs: i64, rhs: i64, true_bb: i64, false_bb: i64) {
    if g_ml_terminated != 0 { return }
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BR_ICMP, MT_VOID, cc, -1, lhs, rhs, -1, mir_pack_bb_pair(true_bb, false_bb))
    g_ml_terminated = 1
}

fn ml_emit_trap(mut m: MirMod, kind: str, msg: str) {
    if g_ml_terminated != 0 { return }
    var args = Vec[i64].with_capacity(2)
    args.push(ml_const_str(mut m, kind))
    args.push(ml_const_str(mut m, msg))
    let _ = ml_emit_rt_call(mut m, "grace_trap", MT_VOID, args)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_UNREACHABLE, MT_VOID, 0, -1, -1, -1, -1, 0)
    g_ml_terminated = 1
}

// std.rt_alloc installs one block of state per Linux thread. Keep these
// offsets in sync with its arena and error fields.
fn ml_thread_ptr(mut m: MirMod) -> i64 {
    let ptr = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_THREAD_PTR, MT_PTR, 0, ptr, -1, -1, -1, 0)
    ptr
}

pub fn ml_error_flag(mut m: MirMod) -> i64 {
    let tls = ml_thread_ptr(mut m)
    let addr = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, addr, tls, -1, 1, 24)
    addr
}

/// Resolve a runtime operation to a Grace function before emitting a call.
pub fn ml_emit_rt_call(mut m: MirMod, sym: str, ret_ty: i64, args: Vec[i64]) -> i64 {
    g_ml_has_call = 1
    var fid = ml_queue_fn(mut m, sym)
    var release_struct = false
    if fid < 0 {
        let target = native_std_symbol(sym)
        if str.len(target) > 0 {
            fid = ml_queue_fn(mut m, target)
            release_struct = str.ends_with(target, "___drop")
        }
    }
    if fid >= 0 {
        let actual_ret = m.fn_ret_ty[fid]
        var dst: i64 = -1
        if actual_ret != MT_VOID { dst = mir_new_vreg(mut m, actual_ret) }
        var coerced = Vec[i64].with_capacity(args.len())
        var i: i64 = 0
        while i < args.len() {
            let pty = ml_fn_param_mty_at(m.fn_names.get(fid), i)
            coerced.push(ml_ensure_ty(mut m, args[i], pty))
            i += 1
        }
        let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL, actual_ret, dst, -1, fid, coerced)
        // __drop releases fields. Release the handle with the same allocator
        // as ordinary struct drops after the destructor has returned.
        if release_struct { let _ = ml_emit_rt_call(mut m, "grace_free", MT_VOID, args) }
        if ret_ty == MT_VOID { return -1 }
        if dst < 0 { return ml_zero_val(mut m, ret_ty, VSUB_I64X2) }
        return ml_ensure_ty(mut m, dst, ret_ty)
    }
    let f = g_ml_defined_fns.get_or(g_ml_fn_name, -1)
    let at = if f < 0 { 0 } else { g_n_start[f] }
    diag_error("native_runtime", str.concat("missing Grace runtime function ", sym), at, at, "")
    ml_zero_val(mut m, ret_ty, VSUB_I64X2)
}

/// Inline 3-instruction Arena bump allocator fast-path with slow-path fallback.
fn ml_emit_alloc_struct(mut m: MirMod, bytes: i64) -> i64 {
    var sz = bytes
    if sz < 8 { sz = 8 }
    sz = (sz + 7) & -8
    let tls = ml_thread_ptr(mut m)

    let cur = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, cur, tls, -1, -1, 8)
    let endp = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, endp, tls, -1, -1, 16)
    let nxt = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, nxt, cur, -1, 1, sz)

    let fast_bb = mir_add_bb(mut m, g_ml_fid)
    let slow_bb = mir_add_bb(mut m, g_ml_fid)
    let done_bb = mir_add_bb(mut m, g_ml_fid)
    ml_emit_br_icmp(mut m, CC_ULE, nxt, endp, fast_bb, slow_bb)

    ml_switch_bb(fast_bb)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, tls, nxt, -1, 8)
    ml_emit_jmp(mut m, done_bb)

    ml_switch_bb(slow_bb)
    var sargs = Vec[i64].with_capacity(1)
    sargs.push(ml_const_i64(mut m, sz))
    let sp = ml_emit_rt_call(mut m, "grace_alloc_struct_slow", MT_PTR, sargs)
    ml_emit_jmp(mut m, done_bb)

    ml_switch_bb(done_bb)
    var pbbs = Vec[i64].with_capacity(2)
    pbbs.push(fast_bb)
    pbbs.push(slow_bb)
    var pvals = Vec[i64].with_capacity(2)
    pvals.push(cur)
    pvals.push(sp)
    let res = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit_phi(mut m, g_ml_cur_bb, MT_PTR, res, pbbs, pvals)
    res
}

// ===========================================================================
// 5. Lexical Local, Drop, Defer, Loop & Catch Stack Management
// ===========================================================================

fn ml_loc_push_all(name: str, slot: i64, kind: i64, mty: i64, vsub: i64, stype: str, tkinds: str, velem: str, is_ptr: i64) {
    g_ml_loc_name.push(name)
    g_ml_loc_slot.push(slot)
    g_ml_loc_kind.push(kind)
    g_ml_loc_mty.push(mty)
    g_ml_loc_vsub.push(vsub)
    g_ml_loc_stype.push(stype)
    g_ml_loc_tkinds.push(tkinds)
    g_ml_loc_velem.push(velem)
    g_ml_loc_is_ptr.push(is_ptr)
}

fn ml_loc_push(name: str, slot: i64, kind: i64, stype: str) {
    let mty = ml_lk_to_mty(kind)
    let vsub = ml_lk_to_vsub(kind)
    ml_loc_push_all(name, slot, kind, mty, vsub, stype, "", "", 0)
}

fn ml_loc_truncate(mark: i64) {
    while g_ml_loc_kind.len() > mark {
        let _ = g_ml_loc_name.pop()
        let _ = g_ml_loc_slot.pop()
        let _ = g_ml_loc_kind.pop()
        let _ = g_ml_loc_mty.pop()
        let _ = g_ml_loc_vsub.pop()
        let _ = g_ml_loc_stype.pop()
        let _ = g_ml_loc_tkinds.pop()
        let _ = g_ml_loc_velem.pop()
        let _ = g_ml_loc_is_ptr.pop()
    }
}

pub fn ml_loc_find(name: str) -> i64 {
    var i: i64 = g_ml_loc_kind.len() - 1
    while i >= g_ml_loc_base {
        if str.eq(g_ml_loc_name.get(i), name) { return i }
        i -= 1
    }
    -1
}

fn ml_defer_push(expr: i64, is_err: i64) {
    g_ml_defer_expr.push(expr)
    g_ml_defer_is_err.push(is_err)
}

fn ml_defer_truncate(mark: i64) {
    while g_ml_defer_expr.len() > mark {
        let _ = g_ml_defer_expr.pop()
        let _ = g_ml_defer_is_err.pop()
    }
}

fn ml_emit_defers_from(mut m: MirMod, mark: i64, is_err: bool) {
    let cur_len = g_ml_defer_expr.len()
    if cur_len <= mark { return }
    var snap = Vec[i64].with_capacity(cur_len - mark)
    var i: i64 = cur_len - 1
    while i >= mark {
        let err_only: i64 = g_ml_defer_is_err[i]
        if is_err || err_only == 0 {
            snap.push(g_ml_defer_expr[i])
        }
        i -= 1
    }
    var j: i64 = 0
    while j < snap.len() {
        if g_ml_terminated != 0 { break }
        let _ = ml_emit_expr(mut m, snap[j])
        j += 1
    }
}

fn ml_struct_drop_sym(stype: str) -> str {
    if str.len(stype) == 0 { return "" }
    let ms = str.concat(stype, "___drop")
    if g_ml_fn_ret_kind.contains(ms) { return ms }
    ""
}

fn ml_drop_push_sfn(name: str, kind: i64, slot: i64, sfn: str) {
    g_ml_drop_name.push(name)
    g_ml_drop_kind.push(kind)
    g_ml_drop_slot.push(slot)
    g_ml_drop_sfn.push(sfn)
}

fn ml_drop_push(name: str, kind: i64, slot: i64) {
    ml_drop_push_sfn(name, kind, slot, "")
}

fn ml_drop_truncate(mark: i64) {
    while g_ml_drop_kind.len() > mark {
        let _ = g_ml_drop_name.pop()
        let _ = g_ml_drop_kind.pop()
        let _ = g_ml_drop_slot.pop()
        let _ = g_ml_drop_sfn.pop()
    }
}

fn ml_emit_drop_ptr_val(mut m: MirMod, v: i64, dsym: str, sdrop_fn: str) {
    if g_ml_terminated != 0 { return }
    let p = ml_ensure_ty(mut m, v, MT_PTR)
    let z = ml_const_i64(mut m, 0)
    let do_bb = mir_add_bb(mut m, g_ml_fid)
    let skip_bb = mir_add_bb(mut m, g_ml_fid)
    ml_emit_br_icmp(mut m, CC_NE, p, z, do_bb, skip_bb)

    ml_switch_bb(do_bb)
    var args = Vec[i64].with_capacity(1)
    args.push(p)
    if str.len(sdrop_fn) > 0 {
        let _ = ml_emit_rt_call(mut m, sdrop_fn, MT_VOID, args)
        let _ = ml_emit_rt_call(mut m, "grace_str_free", MT_VOID, args)
    } else if str.len(dsym) > 0 {
        let _ = ml_emit_rt_call(mut m, dsym, MT_VOID, args)
    }
    ml_emit_jmp(mut m, skip_bb)
    ml_switch_bb(skip_bb)
}

fn ml_emit_drop_one(mut m: MirMod, kind: i64, slot: i64, sfn: str) {
    if g_ml_terminated != 0 { return }
    if kind == LK_STRUCT_DROP {
        if str.len(sfn) == 0 { return }
        let v = ml_load_slot(mut m, slot, MT_PTR, 0)
        let z = ml_const_i64(mut m, 0)
        let do_bb = mir_add_bb(mut m, g_ml_fid)
        let skip_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_NE, v, z, do_bb, skip_bb)
        ml_switch_bb(do_bb)
        var args = Vec[i64].with_capacity(1)
        args.push(v)
        let _ = ml_emit_rt_call(mut m, sfn, MT_VOID, args)
        let _ = ml_emit_rt_call(mut m, "grace_str_free", MT_VOID, args)
        ml_store_slot(mut m, slot, MT_PTR, 0, ml_zero_val(mut m, MT_PTR, 0))
        ml_emit_jmp(mut m, skip_bb)
        ml_switch_bb(skip_bb)
        return
    }
    let dsym = ml_drop_sym(kind)
    if str.len(dsym) == 0 { return }
    let v = ml_load_slot(mut m, slot, MT_PTR, 0)
    let z = ml_const_i64(mut m, 0)
    let do_bb = mir_add_bb(mut m, g_ml_fid)
    let skip_bb = mir_add_bb(mut m, g_ml_fid)
    ml_emit_br_icmp(mut m, CC_NE, v, z, do_bb, skip_bb)
    ml_switch_bb(do_bb)
    var args = Vec[i64].with_capacity(1)
    args.push(v)
    let _ = ml_emit_rt_call(mut m, dsym, MT_VOID, args)
    ml_store_slot(mut m, slot, MT_PTR, 0, ml_zero_val(mut m, MT_PTR, 0))
    ml_emit_jmp(mut m, skip_bb)
    ml_switch_bb(skip_bb)
}

fn ml_emit_drops_from(mut m: MirMod, mark: i64, skip_name: str) {
    var i: i64 = g_ml_drop_kind.len() - 1
    while i >= mark {
        let dk: i64 = g_ml_drop_kind[i]
        if dk != 0 {
            let nm = g_ml_drop_name.get(i)
            if str.len(skip_name) == 0 || !str.eq(nm, skip_name) {
                ml_emit_drop_one(mut m, dk, g_ml_drop_slot[i], g_ml_drop_sfn.get(i))
            }
        }
        i -= 1
    }
}

fn ml_emit_arena_pops(mut m: MirMod, count: i64) {
    var ai: i64 = 0
    while ai < count {
        if g_ml_terminated != 0 { break }
        let empty = Vec[i64].new()
        let _ = ml_emit_rt_call(mut m, "grace_arena_pop", MT_VOID, empty)
        ai += 1
    }
}

fn ml_emit_ret_ok(mut m: MirMod, val: i64) {
    if g_ml_terminated != 0 { return }
    if g_ml_fn_throws != 0 {
        let g_ef = ml_error_flag(mut m)
        let z = ml_const_i64(mut m, 0)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, g_ef, z, -1, 0)
    }
    if g_ml_fn_ret_mty == MT_VOID {
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)
    } else {
        var rv = ml_ensure_ty(mut m, val, g_ml_fn_ret_mty)
        if ml_is_pair(g_ml_fn_ret_lk) {
            let idx = m.fn_param_vregs_start[g_ml_fid] + m.fn_nparams[g_ml_fid] - 1
            let dst = m.fn_param_vregs[idx]
            ml_pair_copy(mut m, dst, rv)
            rv = dst
        }
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_RET, MT_VOID, 0, -1, rv, -1, -1, 0)
    }
    g_ml_terminated = 1
}

/// Transfers control on an error value: jumps to innermost active `catch` block if any,
/// otherwise runs function-level `errdefer`/`defer`/drops and returns error via `grace_err_flag`.
fn ml_emit_throw_val(mut m: MirMod, err_val: i64, err_type: i64) {
    if g_ml_terminated != 0 { return }
    let top = g_ml_catch_bb.len() - 1
    if top >= 0 && m.bb_fn[g_ml_catch_bb[top]] == g_ml_fid {
        let cbb = g_ml_catch_bb[top]
        let eslot = g_ml_catch_eslot[top]
        let cdmark = g_ml_catch_dmark[top]
        let cdefmark = g_ml_catch_defmark[top]
        ml_emit_defers_from(mut m, cdefmark, true)
        ml_emit_drops_from(mut m, cdmark, "")
        let g_ef = ml_error_flag(mut m)
        let z = ml_const_i64(mut m, 0)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, g_ef, z, -1, 0)
        ml_store_slot(mut m, eslot, MT_I64, 0, ml_ensure_ty(mut m, err_val, MT_I64))
        let prev = g_ml_catch_type[top]
        if prev == ML_NO_THROW { g_ml_catch_type[top] = err_type }
        else if ml_infer_type_node_kind(prev) != ml_infer_type_node_kind(err_type) { g_ml_catch_type[top] = -1 }
        ml_emit_jmp(mut m, cbb)
        return
    }
    ml_emit_defers_from(mut m, g_ml_defer_base, true)
    ml_emit_drops_from(mut m, g_ml_drop_base, "")
    ml_emit_arena_pops(mut m, g_ml_arena_depth)
    if g_ml_fn_throws != 0 {
        let g_ef = ml_error_flag(mut m)
        let one = ml_const_i64(mut m, 1)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, g_ef, one, -1, 0)
        if g_ml_fn_ret_mty == MT_VOID {
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)
        } else {
            // A throw carries one opaque word in the normal return register.
            // Convert pointers to integer bits before moving into the FP bank.
            let bits = ml_ensure_ty(mut m, err_val, MT_I64)
            let ev = ml_ensure_ty(mut m, bits, g_ml_fn_ret_mty)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_RET, MT_VOID, 0, -1, ev, -1, -1, 0)
        }
        g_ml_terminated = 1
    } else {
        ml_emit_trap(mut m, "uncaught_throw", "uncaught throw")
    }
}

// ===========================================================================
// 6. Type, Struct Layout, Tuple, Vec[T], Enum & Const-Eval Helpers
// ===========================================================================

fn ml_parse_tuple_idx(s: str) -> i64 {
    let n = str.len(s)
    if n == 0 { return -1 }
    var val: i64 = 0
    var i: i64 = 0
    while i < n {
        let b = str.byte_at(s, i)
        if b < 48 || b > 57 { return -1 }
        val = val * 10 + (b - 48)
        i += 1
    }
    val
}

fn ml_csv_i64_at(csv: str, idx: i64, def_val: i64) -> i64 {
    let n = str.len(csv)
    if n == 0 || idx < 0 { return def_val }
    var cur: i64 = 0
    var start: i64 = 0
    var i: i64 = 0
    while i <= n {
        if i == n || str.byte_at(csv, i) == 44 {
            if cur == idx {
                return str.parse_i64_or(str.slice(csv, start, i), def_val)
            }
            cur += 1
            start = i + 1
        }
        i += 1
    }
    def_val
}

fn ml_fn_param_mty_at(ms: str, idx: i64) -> i64 {
    ml_csv_i64_at(g_ml_fn_param_mtys.get_or(ms, ""), idx, MT_I64)
}

fn ml_ftag_from_name(nm: str) -> i64 {
    if str.eq(nm, "u8") { return FT_U8 }
    if str.eq(nm, "i8") { return FT_I8 }
    if str.eq(nm, "u16") { return FT_U16 }
    if str.eq(nm, "i16") { return FT_I16 }
    if str.eq(nm, "u32") || str.eq(nm, "char") { return FT_U32 }
    if str.eq(nm, "i32") { return FT_I32 }
    if str.eq(nm, "u64") || str.eq(nm, "usize") { return FT_U64 }
    if str.eq(nm, "f32") { return FT_F32 }
    if str.eq(nm, "f64") { return FT_F64 }
    if str.eq(nm, "bool") { return FT_BOOL }
    FT_I64
}

fn ml_ftag_size(ft: i64) -> i64 {
    if ft == FT_U8 || ft == FT_I8 || ft == FT_BOOL { return 1 }
    if ft == FT_U16 || ft == FT_I16 { return 2 }
    if ft == FT_U32 || ft == FT_I32 || ft == FT_F32 { return 4 }
    8
}

fn ml_ftag_from_type_node(ty: i64) -> i64 {
    if ty < 0 { return FT_I64 }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_REFINED { return ml_ftag_from_type_node(g_n_i0[ty]) }
    if k == NK_TY_PATH { return ml_ftag_from_name(g_n_s1.get(ty)) }
    FT_I64
}

fn ml_velem_is_struct(ve: str) -> bool { str.starts_with(ve, "S:") }

fn ml_velem_struct_name(ve: str) -> str {
    if !str.starts_with(ve, "S:") { return "" }
    str.slice(ve, 2, str.len(ve))
}

fn ml_velem_ftag(ve: str) -> i64 {
    if str.len(ve) == 0 || str.starts_with(ve, "S:") { return FT_I64 }
    ml_ftag_from_name(ve)
}

fn ml_velem_size(ve: str) -> i64 {
    if str.len(ve) == 0 { return 8 }
    if str.starts_with(ve, "S:") {
        let sn = str.slice(ve, 2, str.len(ve))
        let sz = g_ml_struct_size.get_or(sn, 8)
        if sz <= 0 { return 8 }
        return sz
    }
    ml_ftag_size(ml_velem_ftag(ve))
}

fn ml_velem_elem_lk(ve: str) -> i64 {
    if str.eq(ve, "f32") || str.eq(ve, "f64") { return LK_FLOAT }
    if str.eq(ve, "bool") { return LK_BOOL }
    LK_SCALAR
}

fn ml_velem_from_name_in(full: str, last: str, mid: i64) -> str {
    if str.eq(last, "i64") || str.eq(last, "isize") { return "" }
    if str.eq(last, "u8") || str.eq(last, "i8") || str.eq(last, "u16") || str.eq(last, "i16") ||
        str.eq(last, "u32") || str.eq(last, "i32") || str.eq(last, "u64") || str.eq(last, "f32") ||
        str.eq(last, "f64") || str.eq(last, "bool")
    {
        return last
    }
    if lk_from_type_name(last) != LK_SCALAR { return "" }
    let dot = str.find(full, ".")
    if dot > 0 {
        let tmod = mod_resolve_alias(mid, str.slice(full, 0, dot))
        if tmod >= 0 {
            let nid = mod_resolve_member(tmod, last)
            if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
                return str.concat("S:", mod_mangle(tmod, last))
            }
        }
    } else {
        let nid = mod_resolve_local(mid, last)
        if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
            return str.concat("S:", mod_mangle(g_res_mod, g_res_name))
        }
        if g_ml_struct_flen.contains(last) {
            return str.concat("S:", last)
        }
    }
    ""
}

fn ml_velem_from_type_in(ty: i64, mid: i64) -> str {
    if ty < 0 { return "" }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_REF { return ml_velem_from_type_in(g_n_i1[ty], mid) }
    if k == NK_TY_PATH && str.eq(g_n_s1.get(ty), "Vec") && ast_clen(ty) > 0 {
        let arg = ast_child(ty, 0)
        if arg >= 0 && g_n_kind[arg] == NK_TY_PATH {
            return ml_velem_from_name_in(g_n_s0.get(arg), g_n_s1.get(arg), mid)
        }
    }
    ""
}

fn ml_velem_from_ctor_recv(recv: i64) -> str {
    if recv < 0 || g_n_kind[recv] != NK_INDEX { return "" }
    let b: i64 = g_n_i0[recv]
    let arg: i64 = g_n_i1[recv]
    if b < 0 || g_n_kind[b] != NK_PATH || !str.eq(g_n_s0.get(b), "Vec") { return "" }
    if arg < 0 { return "" }
    let ak: i64 = g_n_kind[arg]
    if ak == NK_TY_PATH {
        return ml_velem_from_name_in(g_n_s0.get(arg), g_n_s1.get(arg), g_ml_cur_mod)
    }
    if ak == NK_PATH {
        let nm = g_n_s0.get(arg)
        return ml_velem_from_name_in(nm, nm, g_ml_cur_mod)
    }
    if ak == NK_FIELD_ACCESS {
        let ab: i64 = g_n_i0[arg]
        let af = g_n_s0.get(arg)
        if ab >= 0 && g_n_kind[ab] == NK_PATH {
            let full = str.concat(g_n_s0.get(ab), str.concat(".", af))
            return ml_velem_from_name_in(full, af, g_ml_cur_mod)
        }
    }
    ""
}

pub fn ml_infer_type_node_kind(ty: i64) -> i64 {
    if ty < 0 { return LK_SCALAR }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_REF { return ml_infer_type_node_kind(g_n_i1[ty]) }
    if k == NK_TY_REFINED { return ml_infer_type_node_kind(g_n_i0[ty]) }
    if k == NK_TY_FN { return LK_FN }
    if k == NK_TY_TUPLE { return LK_TUPLE }
    if k == NK_TY_SLICE {
        let el: i64 = g_n_i0[ty]
        if el >= 0 && g_n_kind[el] == NK_TY_PATH && str.eq(g_n_s1.get(el), "u8") {
            return LK_BYTES
        }
        return LK_VEC
    }
    if k == NK_TY_PATH {
        let last = g_n_s1.get(ty)
        if str.eq(last, "Vec") && ast_clen(ty) > 0 {
            let ve = ml_velem_from_type_in(ty, g_ml_cur_mod)
            if str.len(ve) > 0 { return LK_FLAT_VEC }
        }
        let lk = lk_from_type_name(last)
        if lk != LK_SCALAR { return lk }
        let full = g_n_s0.get(ty)
        if str.find(full, ".") < 0 {
            let nid = mod_resolve_local(g_ml_cur_mod, last)
            if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
                return lk_from_type_name(g_res_name)
            }
        }
    }
    LK_SCALAR
}

fn ml_encode_tuple_type_kinds(ty: i64) -> str {
    if ty < 0 { return "" }
    var t = ty
    if g_n_kind[t] == NK_TY_REF { t = g_n_i1[t] }
    if t < 0 { return "" }
    if g_n_kind[t] == NK_TY_FN {
        return str.concat("fn:", str.from_i64(ast_clen(t)))
    }
    if g_n_kind[t] != NK_TY_TUPLE { return "" }
    let n = ast_clen(t)
    if n == 0 { return "" }
    var sb = StringBuilder.with_capacity(n * 4)
    var i: i64 = 0
    while i < n {
        if i > 0 { sb.push_byte(44) }
        var ek = ml_infer_type_node_kind(ast_child(t, i))
        if ek == LK_OWNED_STR { ek = LK_STR }
        sb.push_i64(ek)
        i += 1
    }
    sb.finish()
}

fn ml_resolve_type_struct_in(ty: i64, mid: i64) -> str {
    if ty < 0 { return "" }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_REF { return ml_resolve_type_struct_in(g_n_i1[ty], mid) }
    if k == NK_TY_PATH {
        let full = g_n_s0.get(ty)
        let last = g_n_s1.get(ty)
        if lk_from_type_name(last) != LK_SCALAR { return "" }
        let dot = str.find(full, ".")
        if dot > 0 {
            let tmod = mod_resolve_alias(mid, str.slice(full, 0, dot))
            if tmod >= 0 {
                let nid = mod_resolve_member(tmod, last)
                if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
                    return mod_mangle(tmod, last)
                }
            }
        } else {
            let nid = mod_resolve_local(mid, last)
            if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
                if lk_from_type_name(g_res_name) != LK_SCALAR { return "" }
                return mod_mangle(g_res_mod, g_res_name)
            }
        }
        if g_ml_struct_flen.contains(last) { return last }
    }
    ""
}

fn ml_resolve_struct_lit_name(e: i64) -> str {
    let sname = g_n_s0.get(e)
    let malias = g_n_s1.get(e)
    if str.len(malias) > 0 {
        let tmod = mod_resolve_alias(g_ml_cur_mod, malias)
        if tmod >= 0 {
            let nid = mod_resolve_member(tmod, sname)
            if nid >= 0 && g_n_kind[nid] == NK_STRUCT { return mod_mangle(tmod, sname) }
            return mod_mangle(tmod, sname)
        }
    }
    let nid = mod_resolve_local(g_ml_cur_mod, sname)
    if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
        return mod_mangle(g_res_mod, g_res_name)
    }
    sname
}

fn ml_resolve_variant_key(vname: str, full: str) -> str {
    let d1 = str.find(full, ".")
    if d1 > 0 {
        let seg0 = str.slice(full, 0, d1)
        let rest = str.slice(full, d1 + 1, str.len(full))
        let d2 = str.find(rest, ".")
        if d2 > 0 {
            let ename = str.slice(rest, 0, d2)
            let tmod = mod_resolve_alias(g_ml_cur_mod, seg0)
            if tmod >= 0 {
                let k = str.concat(mod_mangle(tmod, ename), str.concat(".", vname))
                if g_ml_var_tag.contains(k) { return k }
            }
        } else {
            let en_nid = mod_resolve_local(g_ml_cur_mod, seg0)
            if en_nid >= 0 && g_n_kind[en_nid] == NK_ENUM {
                let k = str.concat(mod_mangle(g_res_mod, g_res_name), str.concat(".", vname))
                if g_ml_var_tag.contains(k) { return k }
            }
        }
    }
    let en_nid = mod_resolve_variant_in_mod(g_ml_cur_mod, vname)
    if en_nid >= 0 {
        let k = str.concat(mod_mangle(g_n_mod[en_nid], g_n_s0.get(en_nid)), str.concat(".", vname))
        if g_ml_var_tag.contains(k) { return k }
    }
    if g_ml_var_fb_enum.contains(vname) {
        let eidx = g_ml_var_fb_enum.get_or(vname, 0)
        let k = str.concat(g_ml_enum_names.get(eidx), str.concat(".", vname))
        if g_ml_var_tag.contains(k) { return k }
    }
    ""
}

fn ml_resolve_pat_const(full: str, vname: str) -> str {
    let d1 = str.find(full, ".")
    if d1 <= 0 { return "" }
    let rest = str.slice(full, d1 + 1, str.len(full))
    if str.find(rest, ".") >= 0 { return "" }
    let tmod = mod_resolve_alias(g_ml_cur_mod, str.slice(full, 0, d1))
    if tmod < 0 { return "" }
    let nid = mod_resolve_member(tmod, vname)
    if nid >= 0 && g_n_kind[nid] == NK_CONST { return mod_mangle(tmod, vname) }
    ""
}

fn ml_eval_sizeof_or_alignof(arg_e: i64, want_align: bool) -> i64 {
    if arg_e < 0 { return 8 }
    let k: i64 = g_n_kind[arg_e]
    var full: str = ""
    var last: str = ""
    if k == NK_PATH {
        full = g_n_s0.get(arg_e)
        last = full
    } else if k == NK_FIELD_ACCESS {
        let ab: i64 = g_n_i0[arg_e]
        last = g_n_s0.get(arg_e)
        if ab >= 0 && g_n_kind[ab] == NK_PATH {
            full = str.concat(g_n_s0.get(ab), str.concat(".", last))
        }
    }
    if str.len(last) == 0 { return 8 }
    if str.eq(last, "u8") || str.eq(last, "i8") || str.eq(last, "bool") { return 1 }
    if str.eq(last, "u16") || str.eq(last, "i16") { return 2 }
    if str.eq(last, "u32") || str.eq(last, "i32") || str.eq(last, "f32") || str.eq(last, "char") { return 4 }
    if str.eq(last, "u64") || str.eq(last, "i64") || str.eq(last, "f64") || str.eq(last, "usize") || str.eq(last, "isize") || str.eq(last, "str") { return 8 }
    let sk = lk_simd_from_name(last)
    if lk_is_simd_vec(sk) { return lk_simd_byte_width(sk) }
    if str.eq(last, "Vec") || str.eq(last, "Bytes") {
        if want_align { return 8 }
        return 24
    }
    let dot = str.find(full, ".")
    var ms: str = ""
    if dot > 0 {
        let tmod = mod_resolve_alias(g_ml_cur_mod, str.slice(full, 0, dot))
        if tmod >= 0 {
            let nid = mod_resolve_member(tmod, last)
            if nid >= 0 && g_n_kind[nid] == NK_STRUCT { ms = mod_mangle(tmod, last) }
        }
    } else {
        let nid = mod_resolve_local(g_ml_cur_mod, last)
        if nid >= 0 && g_n_kind[nid] == NK_STRUCT { ms = mod_mangle(g_res_mod, g_res_name) }
    }
    if str.len(ms) == 0 && g_ml_struct_size.contains(last) { ms = last }
    if str.len(ms) > 0 {
        if want_align { return g_ml_struct_align.get_or(ms, 8) }
        return g_ml_struct_size.get_or(ms, 8)
    }
    8
}

fn ml_is_const_int_expr(e: i64) -> bool {
    if e < 0 { return false }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT || k == NK_LIT_BOOL || k == NK_LIT_CHAR || k == NK_LIT_BYTE { return true }
    if k == NK_PATH {
        let nid = mod_resolve_local(g_ml_cur_mod, g_n_s0.get(e))
        return nid >= 0 && g_n_kind[nid] == NK_CONST && !g_ml_const_str_idx.contains(mod_mangle(g_res_mod, g_res_name))
    }
    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        return (op == UOP_NEG || op == UOP_BITNOT || op == UOP_NOT) && ml_is_const_int_expr(g_n_i1[e])
    }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        if !ml_is_const_int_expr(g_n_i1[e]) || !ml_is_const_int_expr(g_n_i2[e]) { return false }
        if (op == BOP_DIV || op == BOP_MOD) && ml_eval_const_i64(g_n_i2[e]) == 0 { return false }
        return true
    }
    false
}

fn ml_eval_const_i64(e: i64) -> i64 {
    if e < 0 { return 0 }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT || k == NK_LIT_FLOAT || k == NK_LIT_BOOL || k == NK_LIT_CHAR || k == NK_LIT_BYTE {
        return g_n_i0[e]
    }
    if k == NK_PATH {
        let nid = mod_resolve_local(g_ml_cur_mod, g_n_s0.get(e))
        if nid >= 0 && g_n_kind[nid] == NK_CONST {
            let ms = mod_mangle(g_res_mod, g_res_name)
            if g_ml_const_i64.contains(ms) { return g_ml_const_i64.get_or(ms, 0) }
            let saved = g_ml_cur_mod
            g_ml_cur_mod = g_res_mod
            let v = ml_eval_const_i64(g_n_i1[nid])
            g_ml_cur_mod = saved
            g_ml_const_i64.insert(ms, v)
            return v
        }
        return g_ml_const_i64.get_or(g_n_s0.get(e), 0)
    }
    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fname = g_n_s0.get(e)
        if base >= 0 && g_n_kind[base] == NK_PATH {
            let tmod = mod_resolve_alias(g_ml_cur_mod, g_n_s0.get(base))
            if tmod >= 0 {
                let nid = mod_resolve_member(tmod, fname)
                if nid >= 0 && g_n_kind[nid] == NK_CONST {
                    let ms = mod_mangle(tmod, fname)
                    if g_ml_const_i64.contains(ms) { return g_ml_const_i64.get_or(ms, 0) }
                    let saved = g_ml_cur_mod
                    g_ml_cur_mod = tmod
                    let v = ml_eval_const_i64(g_n_i1[nid])
                    g_ml_cur_mod = saved
                    g_ml_const_i64.insert(ms, v)
                    return v
                }
            }
        }
        return 0
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH && ast_clen(e) >= 1 {
            let cn = g_n_s0.get(cal)
            if str.eq(cn, "sizeof") { return ml_eval_sizeof_or_alignof(g_n_i0[ast_child(e, 0)], false) }
            if str.eq(cn, "alignof") { return ml_eval_sizeof_or_alignof(g_n_i0[ast_child(e, 0)], true) }
        }
        return 0
    }
    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        let v = ml_eval_const_i64(g_n_i1[e])
        if op == UOP_NEG { return 0 - v }
        if op == UOP_BITNOT { return ~v }
        if op == UOP_NOT { return if v == 0 { 1 } else { 0 } }
        return v
    }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        let l = ml_eval_const_i64(g_n_i1[e])
        let r = ml_eval_const_i64(g_n_i2[e])
        if op == BOP_ADD { return l + r }
        if op == BOP_SUB { return l - r }
        if op == BOP_MUL { return l * r }
        if op == BOP_DIV && r != 0 { return l / r }
        if op == BOP_MOD && r != 0 { return l % r }
        if op == BOP_SHL { return l << r }
        if op == BOP_SHR { return l >> r }
        if op == BOP_BITOR { return l | r }
        if op == BOP_BITAND { return l & r }
        if op == BOP_BITXOR { return l ^ r }
    }
    0
}

// ===========================================================================
// 7. Expression Metadata Inference (Kind, Struct Type, Tuple Kinds, Vec[T])
// ===========================================================================

fn ml_infer_expr_velem(e: i64) -> str {
    if e < 0 { return "" }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH {
        let nm = g_n_s0.get(e)
        let lidx = ml_loc_find(nm)
        if lidx >= 0 { return g_ml_loc_velem.get(lidx) }
        let nid = mod_resolve_local(g_ml_cur_mod, nm)
        if nid >= 0 && g_n_kind[nid] == NK_STATIC {
            return g_ml_static_velem.get_or(mod_mangle(g_res_mod, g_res_name), "")
        }
        return ""
    }
    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fname = g_n_s0.get(e)
        if base >= 0 && g_n_kind[base] == NK_PATH && ml_loc_find(g_n_s0.get(base)) < 0 {
            let tmod = mod_resolve_alias(g_ml_cur_mod, g_n_s0.get(base))
            if tmod >= 0 {
                let nid = mod_resolve_member(tmod, fname)
                if nid >= 0 && g_n_kind[nid] == NK_STATIC {
                    return g_ml_static_velem.get_or(mod_mangle(tmod, fname), "")
                }
            }
        }
        let bst = ml_infer_expr_stype(base)
        if str.len(bst) > 0 {
            return g_ml_struct_fvelem.get_or(str.concat(bst, str.concat(".", fname)), "")
        }
        return ""
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let mth = g_n_s0.get(e)
        let ve = ml_velem_from_ctor_recv(r)
        if str.len(ve) > 0 && (str.eq(mth, "new") || str.eq(mth, "with_capacity") || str.eq(mth, "zeroed")) {
            return ve
        }
        if r >= 0 && g_n_kind[r] == NK_PATH && ml_loc_find(g_n_s0.get(r)) < 0 {
            let tmod = mod_resolve_alias(g_ml_cur_mod, g_n_s0.get(r))
            if tmod >= 0 {
                let nid = mod_resolve_member(tmod, mth)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    return g_ml_fn_ret_velem.get_or(mod_mangle(tmod, mth), "")
                }
            }
        }
        let rst = ml_infer_expr_stype(r)
        if str.len(rst) > 0 {
            return g_ml_fn_ret_velem.get_or(str.concat(rst, str.concat("_", mth)), "")
        }
        return ""
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let nid = mod_resolve_local(g_ml_cur_mod, g_n_s0.get(cal))
            if nid >= 0 && g_n_kind[nid] == NK_FN {
                return g_ml_fn_ret_velem.get_or(mod_mangle(g_res_mod, g_res_name), "")
            }
        }
        return ""
    }
    if k == NK_UNARY && (g_n_i0[e] == UOP_TAKE || g_n_i0[e] == UOP_MUT) {
        return ml_infer_expr_velem(g_n_i1[e])
    }
    ""
}

fn ml_infer_expr_stype(e: i64) -> str {
    if e < 0 { return "" }
    let k: i64 = g_n_kind[e]
    if k == NK_STRUCT_LIT { return ml_resolve_struct_lit_name(e) }
    if k == NK_CAST { return ml_resolve_type_struct_in(g_n_i1[e], g_ml_cur_mod) }
    if k == NK_INDEX {
        let ve = ml_infer_expr_velem(g_n_i0[e])
        if ml_velem_is_struct(ve) { return ml_velem_struct_name(ve) }
        return ""
    }
    if k == NK_PATH {
        let nm = g_n_s0.get(e)
        let lidx = ml_loc_find(nm)
        if lidx >= 0 { return g_ml_loc_stype.get(lidx) }
        let nid = mod_resolve_local(g_ml_cur_mod, nm)
        if nid >= 0 && g_n_kind[nid] == NK_STATIC {
            return g_ml_static_stype.get_or(mod_mangle(g_res_mod, g_res_name), "")
        }
        return ""
    }
    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fname = g_n_s0.get(e)
        if base >= 0 && g_n_kind[base] == NK_PATH {
            let bn = g_n_s0.get(base)
            if ml_loc_find(bn) < 0 {
                let tmod = mod_resolve_alias(g_ml_cur_mod, bn)
                if tmod >= 0 {
                    let nid = mod_resolve_member(tmod, fname)
                    if nid >= 0 && g_n_kind[nid] == NK_STATIC {
                        return g_ml_static_stype.get_or(mod_mangle(tmod, fname), "")
                    }
                    return ""
                }
            }
        }
        let bst = ml_infer_expr_stype(base)
        if str.len(bst) > 0 {
            return g_ml_struct_fstype.get_or(str.concat(bst, str.concat(".", fname)), "")
        }
        return ""
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let cn = g_n_s0.get(cal)
            if ml_loc_find(cn) < 0 {
                let nid = mod_resolve_local(g_ml_cur_mod, cn)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    return g_ml_fn_ret_stype.get_or(mod_mangle(g_res_mod, g_res_name), "")
                }
            }
        }
        return ""
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let mth = g_n_s0.get(e)
        if r >= 0 && g_n_kind[r] == NK_PATH {
            let rn = g_n_s0.get(r)
            if ml_loc_find(rn) < 0 {
                let tmod = mod_resolve_alias(g_ml_cur_mod, rn)
                if tmod >= 0 {
                    let nid = mod_resolve_member(tmod, mth)
                    if nid >= 0 && g_n_kind[nid] == NK_FN {
                        return g_ml_fn_ret_stype.get_or(mod_mangle(tmod, mth), "")
                    }
                    return ""
                }
                let nid = mod_resolve_local(g_ml_cur_mod, rn)
                if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
                    let ms = str.concat(mod_mangle(g_res_mod, g_res_name), str.concat("_", mth))
                    return g_ml_fn_ret_stype.get_or(ms, "")
                }
            }
        }
        if r >= 0 && g_n_kind[r] == NK_FIELD_ACCESS {
            let b: i64 = g_n_i0[r]
            if b >= 0 && g_n_kind[b] == NK_PATH && ml_loc_find(g_n_s0.get(b)) < 0 {
                let tmod = mod_resolve_alias(g_ml_cur_mod, g_n_s0.get(b))
                if tmod >= 0 {
                    let tname = g_n_s0.get(r)
                    let tnid = mod_resolve_member(tmod, tname)
                    if tnid >= 0 && g_n_kind[tnid] == NK_STRUCT {
                        let ms = str.concat(mod_mangle(tmod, tname), str.concat("_", mth))
                        return g_ml_fn_ret_stype.get_or(ms, "")
                    }
                }
            }
        }
        let rst = ml_infer_expr_stype(r)
        if str.len(rst) > 0 {
            let ms = str.concat(rst, str.concat("_", mth))
            return g_ml_fn_ret_stype.get_or(ms, "")
        }
        return ""
    }
    if k == NK_BLOCK { return ml_infer_expr_stype(g_n_i0[e]) }
    if k == NK_IF && g_n_i1[e] >= 0 { return ml_infer_expr_stype(g_n_i0[g_n_i1[e]]) }
    if k == NK_MATCH && ast_clen(e) > 0 { return ml_infer_expr_stype(g_n_i2[ast_child(e, 0)]) }
    if k == NK_TRY || k == NK_CATCH || k == NK_COMPTIME || k == NK_HANDLE {
        return ml_infer_expr_stype(g_n_i0[e])
    }
    if k == NK_UNARY && g_n_i0[e] == UOP_TAKE { return ml_infer_expr_stype(g_n_i1[e]) }
    ""
}

fn ml_infer_expr_tkinds(e: i64) -> str {
    if e < 0 { return "" }
    let k: i64 = g_n_kind[e]
    if k == NK_CLOSURE { return str.concat("fn:", str.from_i64(ast_clen(e))) }
    if k == NK_TUPLE {
        let n = ast_clen(e)
        if n == 0 { return "" }
        var sb = StringBuilder.with_capacity(n * 4)
        var i: i64 = 0
        while i < n {
            if i > 0 { sb.push_byte(44) }
            var ek = ml_infer_expr_kind(ast_child(e, i))
            if ek == LK_OWNED_STR { ek = LK_STR }
            sb.push_i64(ek)
            i += 1
        }
        return sb.finish()
    }
    if k == NK_PATH {
        let lidx = ml_loc_find(g_n_s0.get(e))
        if lidx >= 0 { return g_ml_loc_tkinds.get(lidx) }
        let nid = mod_resolve_local(g_ml_cur_mod, g_n_s0.get(e))
        if nid >= 0 && g_n_kind[nid] == NK_FN {
            return str.concat("fn:", str.from_i64(g_ml_fn_param_count.get_or(mod_mangle(g_res_mod, g_res_name), 0)))
        }
        return ""
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let nid = mod_resolve_local(g_ml_cur_mod, g_n_s0.get(cal))
            if nid >= 0 && g_n_kind[nid] == NK_FN {
                return g_ml_fn_ret_tkinds.get_or(mod_mangle(g_res_mod, g_res_name), "")
            }
        }
        return ""
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let mth = g_n_s0.get(e)
        if r >= 0 && g_n_kind[r] == NK_PATH && ml_loc_find(g_n_s0.get(r)) < 0 {
            let tmod = mod_resolve_alias(g_ml_cur_mod, g_n_s0.get(r))
            if tmod >= 0 {
                let nid = mod_resolve_member(tmod, mth)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    return g_ml_fn_ret_tkinds.get_or(mod_mangle(tmod, mth), "")
                }
            }
        }
        let rst = ml_infer_expr_stype(r)
        if str.len(rst) > 0 {
            return g_ml_fn_ret_tkinds.get_or(str.concat(rst, str.concat("_", mth)), "")
        }
        return ""
    }
    if k == NK_BLOCK { return ml_infer_expr_tkinds(g_n_i0[e]) }
    if k == NK_IF && g_n_i1[e] >= 0 { return ml_infer_expr_tkinds(g_n_i0[g_n_i1[e]]) }
    if k == NK_MATCH && ast_clen(e) > 0 { return ml_infer_expr_tkinds(g_n_i2[ast_child(e, 0)]) }
    ""
}

fn ml_array_lit_is_str(e: i64) -> bool {
    if e < 0 || g_n_kind[e] != NK_ARRAY_LIT || ast_clen(e) == 0 { return false }
    lk_is_str(ml_infer_expr_kind(ast_child(e, 0)))
}

fn ml_call_owns_result(sym: str, kind: i64) -> bool {
    if kind == LK_UINODE { return g_ml_ui_owned.contains(sym) }
    str.len(ml_drop_sym(kind)) > 0
}

pub fn ml_infer_expr_kind(e: i64) -> i64 {
    g_ml_infer_owned = 0
    if e < 0 { return LK_SCALAR }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_BOOL { return LK_BOOL }
    if k == NK_LIT_FLOAT { return LK_FLOAT }
    if k == NK_CLOSURE { return LK_FN }
    if k == NK_TUPLE { return LK_TUPLE }
    if k == NK_IS { return LK_BOOL }
    if k == NK_CAST { return ml_infer_type_node_kind(g_n_i1[e]) }
    if k == NK_LIT_STR || k == NK_LIT_CSTR || k == NK_LIT_TAGSTR { return LK_STR }
    if k == NK_INTERP_STR { g_ml_infer_owned = 1; return LK_OWNED_STR }
    if k == NK_VIEW {
        if g_n_i0[e] == VIEW_UI { g_ml_infer_owned = 1; return LK_UINODE }
        lower_html_view(e)
        if hop_is_pure_static() { return LK_STR }
        g_ml_infer_owned = 1
        return LK_OWNED_STR
    }
    if k == NK_LIT_BSTR { g_ml_infer_owned = 1; return LK_VEC }
    if k == NK_ARRAY_LIT {
        g_ml_infer_owned = 1
        if ml_array_lit_is_str(e) { g_ml_infer_owned = 1; return LK_STRVEC }
        g_ml_infer_owned = 1
        return LK_VEC
    }
    if k == NK_INDEX {
        let bk = ml_infer_expr_kind(g_n_i0[e])
        if bk == LK_STRVEC || bk == LK_DICT { g_ml_infer_owned = 1; return LK_OWNED_STR }
        if lk_is_flat_vec(bk) {
            g_ml_infer_owned = 0
            return ml_velem_elem_lk(ml_infer_expr_velem(g_n_i0[e]))
        }
        g_ml_infer_owned = 0
        return LK_SCALAR
    }
    if k == NK_STRUCT_LIT {
        let sn = ml_resolve_struct_lit_name(e)
        if str.len(ml_struct_drop_sym(sn)) > 0 { g_ml_infer_owned = 1 }
        return LK_SCALAR
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let cn = g_n_s0.get(cal)
            if ml_loc_find(cn) < 0 {
                if g_ml_ext_fn_ret_lk.contains(cn) {
                    return g_ml_ext_fn_ret_lk.get_or(cn, LK_SCALAR)
                }
                let nid = mod_resolve_local(g_ml_cur_mod, cn)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    let ms = mod_mangle(g_res_mod, g_res_name)
                    let rk = g_ml_fn_ret_kind.get_or(ms, LK_SCALAR)
                    if ml_call_owns_result(ms, rk) { g_ml_infer_owned = 1 }
                    else if !g_ml_fn_ret_is_ref.contains(ms) && str.len(ml_struct_drop_sym(g_ml_fn_ret_stype.get_or(ms, ""))) > 0 {
                        g_ml_infer_owned = 1
                    }
                    return rk
                }
            }
        }
        return LK_SCALAR
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let mth = g_n_s0.get(e)
        if r >= 0 && g_n_kind[r] == NK_INDEX {
            let ve = ml_velem_from_ctor_recv(r)
            if str.eq(mth, "new") || str.eq(mth, "with_capacity") || str.eq(mth, "zeroed") {
                if str.len(ve) > 0 { g_ml_infer_owned = 1; return LK_FLAT_VEC }
                let b: i64 = g_n_i0[r]
                if b >= 0 && g_n_kind[b] == NK_PATH && str.eq(g_n_s0.get(b), "Vec") {
                    g_ml_infer_owned = 1
                    return LK_VEC
                }
            }
        }
        if r >= 0 && g_n_kind[r] == NK_PATH {
            let p = g_n_s0.get(r)
            if ml_loc_find(p) < 0 {
                if str.eq(p, "__mem") {
                    if str.eq(mth, "load_f64") || str.eq(mth, "load_f32") || str.eq(mth, "foreign_f64") { return LK_FLOAT }
                    if str.eq(mth, "load_u8x16") { return LK_U8X16 }
                    if str.eq(mth, "load_u8x32") { return LK_U8X32 }
                    if str.eq(mth, "load_i32x4") { return LK_I32X4 }
                    if str.eq(mth, "load_i32x8") { return LK_I32X8 }
                    if str.eq(mth, "str_from_ptr") { return LK_STR }
                    return LK_SCALAR
                }
                if str.eq(p, "__cpu") {
                    if str.eq(mth, "bits_to_f64") || str.eq(mth, "bits_to_f32") || str.eq(mth, "f16_to_f32") ||
                        str.eq(mth, "sqrt") || str.eq(mth, "fabs") || str.eq(mth, "floor") ||
                        str.eq(mth, "ceil") || str.eq(mth, "round") || str.eq(mth, "trunc") ||
                        str.eq(mth, "fma") || str.eq(mth, "fmin") || str.eq(mth, "fmax")
                    {
                        return LK_FLOAT
                    }
                    if str.eq(mth, "aesenc") || str.eq(mth, "aesenclast") || str.eq(mth, "aeskeygen") ||
                        str.eq(mth, "pclmul") || str.eq(mth, "sha256rnds2") || str.eq(mth, "sha256msg1") ||
                        str.eq(mth, "sha256msg2") || str.eq(mth, "x64_lo128") || str.eq(mth, "x64_hi128")
                    {
                        return LK_U8X16
                    }
                    if str.eq(mth, "arm64_sha256h") || str.eq(mth, "arm64_sha256h2") ||
                        str.eq(mth, "arm64_sha256su0") || str.eq(mth, "arm64_sha256su1") ||
                        str.eq(mth, "x64_pshufd") || str.eq(mth, "x64_palignr")
                    {
                        return LK_I32X4
                    }
                    if str.eq(mth, "x64_mulhuw") || str.eq(mth, "x64_mullw") ||
                        str.eq(mth, "x64_maddubsw") || str.eq(mth, "x64_maddwd")
                    {
                        return LK_U8X32
                    }
                    return LK_SCALAR
                }
                if str.eq(p, "__sys") || str.eq(p, "__atomic") { return LK_SCALAR }
                if str.eq(p, "__rt") {
                    let rtk = rt_return_kind(mth)
                    if str.len(ml_drop_sym(rtk)) > 0 { g_ml_infer_owned = 1 }
                    return rtk
                }
                let ssk = lk_simd_from_name(p)
                if ssk != 0 {
                    let rtk = rt_static_ctor_kind(p, mth)
                    if rtk != LK_SCALAR { g_ml_infer_owned = 0; return rtk }
                }
                if str.eq(p, "Vec") || str.eq(p, "Bytes") || str.eq(p, "Arena") || str.eq(p, "StringBuilder") || str.eq(p, "StrVec") {
                    let rtk = rt_static_ctor_kind(p, mth)
                    if rtk != LK_SCALAR {
                        if str.len(ml_drop_sym(rtk)) > 0 { g_ml_infer_owned = 1 }
                        return rtk
                    }
                }
                let tmod = mod_resolve_alias(g_ml_cur_mod, p)
                if tmod >= 0 {
                    let nid = mod_resolve_member(tmod, mth)
                    if nid >= 0 && g_n_kind[nid] == NK_FN {
                        let ms = mod_mangle(tmod, mth)
                        let rk = g_ml_fn_ret_kind.get_or(ms, LK_SCALAR)
                        if ml_call_owns_result(ms, rk) { g_ml_infer_owned = 1 }
                        else if !g_ml_fn_ret_is_ref.contains(ms) && str.len(ml_struct_drop_sym(g_ml_fn_ret_stype.get_or(ms, ""))) > 0 {
                            g_ml_infer_owned = 1
                        }
                        return rk
                    }
                }
                let snid = mod_resolve_local(g_ml_cur_mod, p)
                if snid >= 0 && g_n_kind[snid] == NK_STRUCT {
                    let ms = str.concat(mod_mangle(g_res_mod, g_res_name), str.concat("_", mth))
                    if g_ml_fn_ret_kind.contains(ms) {
                        let rk = g_ml_fn_ret_kind.get_or(ms, LK_SCALAR)
                        if ml_call_owns_result(ms, rk) { g_ml_infer_owned = 1 }
                        else if !g_ml_fn_ret_is_ref.contains(ms) && str.len(ml_struct_drop_sym(g_ml_fn_ret_stype.get_or(ms, ""))) > 0 {
                            g_ml_infer_owned = 1
                        }
                        return rk
                    }
                    let rtk = rt_static_ctor_kind(g_res_name, mth)
                    if rtk != LK_SCALAR {
                        if str.len(ml_drop_sym(rtk)) > 0 { g_ml_infer_owned = 1 }
                        return rtk
                    }
                }
                // Fallback for prelude/built-in static constructors (`HashMap`, `StrMap`, etc.)
                let brtk = rt_static_ctor_kind(p, mth)
                if brtk != LK_SCALAR {
                    if str.len(ml_drop_sym(brtk)) > 0 { g_ml_infer_owned = 1 }
                    return brtk
                }
            }
        }
        if r >= 0 && g_n_kind[r] == NK_FIELD_ACCESS {
            let b: i64 = g_n_i0[r]
            if b >= 0 && g_n_kind[b] == NK_PATH && ml_loc_find(g_n_s0.get(b)) < 0 {
                let tmod = mod_resolve_alias(g_ml_cur_mod, g_n_s0.get(b))
                if tmod >= 0 {
                    let tname = g_n_s0.get(r)
                    let tnid = mod_resolve_member(tmod, tname)
                    if tnid >= 0 && g_n_kind[tnid] == NK_STRUCT {
                        let ms = str.concat(mod_mangle(tmod, tname), str.concat("_", mth))
                        if g_ml_fn_ret_kind.contains(ms) {
                            let rk = g_ml_fn_ret_kind.get_or(ms, LK_SCALAR)
                            if ml_call_owns_result(ms, rk) { g_ml_infer_owned = 1 }
                            else if !g_ml_fn_ret_is_ref.contains(ms) && str.len(ml_struct_drop_sym(g_ml_fn_ret_stype.get_or(ms, ""))) > 0 {
                                g_ml_infer_owned = 1
                            }
                            return rk
                        }
                        let rtk = rt_static_ctor_kind(tname, mth)
                        if rtk != LK_SCALAR {
                            if str.len(ml_drop_sym(rtk)) > 0 { g_ml_infer_owned = 1 }
                            return rtk
                        }
                    }
                }
            }
        }
        let rst = ml_infer_expr_stype(r)
        if str.len(rst) > 0 {
            let ms = str.concat(rst, str.concat("_", mth))
            if g_ml_fn_ret_kind.contains(ms) {
                let rk = g_ml_fn_ret_kind.get_or(ms, LK_SCALAR)
                if ml_call_owns_result(ms, rk) { g_ml_infer_owned = 1 }
                else if !g_ml_fn_ret_is_ref.contains(ms) && str.len(ml_struct_drop_sym(g_ml_fn_ret_stype.get_or(ms, ""))) > 0 {
                    g_ml_infer_owned = 1
                }
                return rk
            }
        }
        let rk = ml_infer_expr_kind(r)
        if rk >= LK_UI_APP && rk <= LK_UI_ROUTE_CTX {
            let decl = g_ml_ui_methods.get_or(native_ui_symbol(rk, mth), -1)
            g_ml_infer_owned = 0
            if decl >= 0 { return ml_infer_type_node_kind(g_n_i1[decl]) }
        }
        if rk == LK_UINODE && str.eq(mth, "prop_f64") {
            g_ml_infer_owned = 0
            return LK_FLOAT
        }
        if rk == LK_HTTP_REQ || rk == LK_HTTP_CLIENT_RESP {
            if str.eq(mth, "json") { g_ml_infer_owned = 1; return LK_JSON }
            g_ml_infer_owned = 0
            if str.eq(mth, "query_i64") || str.eq(mth, "status") { return LK_SCALAR }
            if str.eq(mth, "ok") { return LK_BOOL }
            return LK_STR
        }
        if rk == LK_HTTP_RESP { g_ml_infer_owned = 0; return LK_HTTP_RESP }
        if rk == LK_CLI && (str.eq(mth, "help_text") || str.eq(mth, "pos") || str.eq(mth, "subcommand")) {
            g_ml_infer_owned = 1
            return LK_OWNED_STR
        }
        if lk_is_simd(rk) {
            var a0k: i64 = LK_SCALAR
            if ast_clen(e) > 0 { a0k = ml_infer_expr_kind(g_n_i0[ast_child(e, 0)]) }
            g_ml_infer_owned = 0
            return simd_method_ret_kind(rk, mth, a0k)
        }
        if lk_is_flat_vec(rk) {
            if str.eq(mth, "is_empty") { g_ml_infer_owned = 0; return LK_BOOL }
            if str.eq(mth, "pop") { g_ml_infer_owned = 0; return ml_velem_elem_lk(ml_infer_expr_velem(r)) }
            g_ml_infer_owned = 0
            return LK_SCALAR
        }
        if lk_is_bytes(rk) {
            if str.eq(mth, "slice_str") || str.eq(mth, "to_str") { g_ml_infer_owned = 1; return LK_OWNED_STR }
            if str.eq(mth, "slice_copy") { g_ml_infer_owned = 1; return LK_BYTES }
            if str.eq(mth, "read_f32_le") || str.eq(mth, "read_f64_le") { g_ml_infer_owned = 0; return LK_FLOAT }
            if str.eq(mth, "slice_eq") || str.eq(mth, "slice_eq_str") || str.eq(mth, "eq") || str.eq(mth, "is_empty") {
                g_ml_infer_owned = 0
                return LK_BOOL
            }
        }
        if (lk_is_str(rk) && (str.eq(mth, "split") || str.eq(mth, "lines"))) ||
            (rk == LK_DICT && str.eq(mth, "keys")) ||
            (rk == LK_REGEX && str.eq(mth, "find_all"))
        {
            g_ml_infer_owned = 1
            return LK_STRVEC
        }
        if (lk_is_str(rk) && (str.eq(mth, "parse_f64") || str.eq(mth, "parse_f64_or"))) ||
            (rk == LK_JSON && (str.eq(mth, "get_f64") || str.eq(mth, "at_f64")))
        {
            g_ml_infer_owned = 0
            return LK_FLOAT
        }
        if (lk_is_str(rk) && str_owned_method(mth) != "") ||
            str.eq(mth, "finish") || str.eq(mth, "get_str") || str.eq(mth, "at_str") ||
            str.eq(mth, "get_path") || str.eq(mth, "to_str") ||
            str.eq(mth, "tag") || str.eq(mth, "id") || str.eq(mth, "class") ||
            str.eq(mth, "text") || str.eq(mth, "prop") || str.eq(mth, "to_json") ||
            str.eq(mth, "to_html") || str.eq(mth, "join") ||
            (rk == LK_REGEX && str.eq(mth, "replace_all"))
        {
            g_ml_infer_owned = 1
            return LK_OWNED_STR
        }
        if (rk == LK_STRVEC && (str.eq(mth, "get") || str.eq(mth, "pop"))) ||
            (rk == LK_DICT && (str.eq(mth, "get") || str.eq(mth, "get_or"))) ||
            (rk == LK_CLI && str.eq(mth, "get")) ||
            (rk == LK_REGEX && (str.eq(mth, "find") || str.eq(mth, "group")))
        {
            g_ml_infer_owned = 1
            return LK_OWNED_STR
        }
        if rk == LK_UINODE && (str.eq(mth, "child") || str.eq(mth, "find_id")) {
            g_ml_infer_owned = 1
            return LK_UINODE
        }
        if str.eq(mth, "is_empty") || str.eq(mth, "contains") || str.eq(mth, "starts_with") ||
            str.eq(mth, "ends_with") || str.eq(mth, "has_prop") || str.eq(mth, "is_valid") ||
            str.eq(mth, "is_match") || str.eq(mth, "has_key") || str.eq(mth, "has") ||
            str.eq(mth, "ok") || str.eq(mth, "get_bool") || str.eq(mth, "test")
        {
            g_ml_infer_owned = 0
            return LK_BOOL
        }
        g_ml_infer_owned = 0
        return LK_SCALAR
    }
    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fname = g_n_s0.get(e)
        let tidx = ml_parse_tuple_idx(fname)
        if tidx >= 0 {
            return ml_csv_i64_at(ml_infer_expr_tkinds(base), tidx, LK_SCALAR)
        }
        if base >= 0 && g_n_kind[base] == NK_PATH && ml_loc_find(g_n_s0.get(base)) < 0 {
            let tmod = mod_resolve_alias(g_ml_cur_mod, g_n_s0.get(base))
            if tmod >= 0 {
                let nid = mod_resolve_member(tmod, fname)
                if nid >= 0 {
                    let ms = mod_mangle(tmod, fname)
                    let nk: i64 = g_n_kind[nid]
                    if nk == NK_STATIC { return g_ml_static_kind.get_or(ms, LK_SCALAR) }
                    if nk == NK_CONST {
                        if g_ml_const_str_idx.contains(ms) { return LK_STR }
                        return ml_infer_type_node_kind(g_n_i0[nid])
                    }
                    if nk == NK_FN { return LK_FN }
                }
                return LK_SCALAR
            }
        }
        let st = ml_infer_expr_stype(base)
        if str.len(st) > 0 {
            let key = str.concat(st, str.concat(".", fname))
            if g_ml_struct_fkind.contains(key) {
                return g_ml_struct_fkind.get_or(key, LK_SCALAR)
            }
        }
        return LK_SCALAR
    }
    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        let ik = ml_infer_expr_kind(g_n_i1[e])
        if op == UOP_NOT { return LK_BOOL }
        if op == UOP_BITNOT && lk_is_simd(ik) { g_ml_infer_owned = 0; return ik }
        if op == UOP_NEG && ik == LK_FLOAT { g_ml_infer_owned = 0; return LK_FLOAT }
        if op == UOP_TAKE { return ik }
        return LK_SCALAR
    }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        if op == BOP_COALESCE {
            let lk = ml_infer_expr_kind(g_n_i1[e])
            g_ml_infer_owned = 0
            if lk == LK_OWNED_STR { return LK_STR }
            return lk
        }
        if op >= BOP_EQ && op <= BOP_OR { return LK_BOOL }
        let lk = ml_infer_expr_kind(g_n_i1[e])
        let rk = ml_infer_expr_kind(g_n_i2[e])
        if lk_is_simd(lk) { g_ml_infer_owned = 0; return lk }
        if lk_is_simd(rk) { g_ml_infer_owned = 0; return rk }
        if op == BOP_ADD && lk_is_str(lk) && lk_is_str(rk) {
            g_ml_infer_owned = 1
            return LK_OWNED_STR
        }
        if (op == BOP_ADD || op == BOP_SUB || op == BOP_MUL || op == BOP_DIV) &&
            (lk == LK_FLOAT || rk == LK_FLOAT)
        {
            g_ml_infer_owned = 0
            return LK_FLOAT
        }
        g_ml_infer_owned = 0
        return LK_SCALAR
    }
    if k == NK_PATH {
        let nm = g_n_s0.get(e)
        let lidx = ml_loc_find(nm)
        if lidx >= 0 { return g_ml_loc_kind[lidx] }
        let nid = mod_resolve_local(g_ml_cur_mod, nm)
        if nid >= 0 {
            let ms = mod_mangle(g_res_mod, g_res_name)
            let nk: i64 = g_n_kind[nid]
            if nk == NK_STATIC { return g_ml_static_kind.get_or(ms, LK_SCALAR) }
            if nk == NK_CONST {
                if g_ml_const_str_idx.contains(ms) { return LK_STR }
                return ml_infer_type_node_kind(g_n_i0[nid])
            }
            if nk == NK_FN { return LK_FN }
        }
        return LK_SCALAR
    }
    if k == NK_IF {
        let tb: i64 = g_n_i1[e]
        if tb >= 0 && g_n_i0[tb] >= 0 {
            let tk = ml_infer_expr_kind(g_n_i0[tb])
            g_ml_infer_owned = 0
            if tk == LK_OWNED_STR { return LK_STR }
            return tk
        }
        return LK_SCALAR
    }
    if k == NK_MATCH {
        if ast_clen(e) > 0 {
            let tk = ml_infer_expr_kind(g_n_i2[ast_child(e, 0)])
            g_ml_infer_owned = 0
            if tk == LK_OWNED_STR { return LK_STR }
            return tk
        }
        return LK_SCALAR
    }
    if k == NK_BLOCK {
        let t: i64 = g_n_i0[e]
        if t >= 0 { return ml_infer_expr_kind(t) }
    }
    if k == NK_CATCH {
        let success = ml_infer_expr_kind(g_n_i0[e])
        if success == LK_OWNED_STR && g_ml_infer_owned != 0 {
            if ml_infer_expr_kind(g_n_i1[e]) != LK_OWNED_STR || g_ml_infer_owned == 0 {
                g_ml_infer_owned = 0
                return LK_STR
            }
        }
        return success
    }
    if k == NK_TRY || k == NK_COMPTIME || k == NK_HANDLE {
        return ml_infer_expr_kind(g_n_i0[e])
    }
    LK_SCALAR
}

// A method name alone cannot prove ownership. A user-defined slice_str may
// return a borrowed string, whereas Bytes.slice_str always allocates a copy.
fn ml_bytes_param(f: i64, receiver: i64) -> bool {
    if receiver < 0 || g_n_kind[receiver] != NK_PATH { return false }
    let name = g_n_s0.get(receiver)
    var i = 0
    while i < ast_clen(f) {
        let p = ast_child(f, i)
        if g_n_kind[p] == NK_PARAM && str.eq(g_n_s0.get(p), name) {
            return lk_is_bytes(ml_infer_type_node_kind(g_n_i1[p]))
        }
        i += 1
    }
    false
}

fn ml_owned_result(f: i64, kind: i64, e: i64) -> bool {
    if e < 0 { return false }
    let k: i64 = g_n_kind[e]
    if kind == LK_UINODE { return k == NK_VIEW && g_n_i0[e] == VIEW_UI }
    if k == NK_INTERP_STR { return true }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let mth = g_n_s0.get(e)
        if r >= 0 && g_n_kind[r] == NK_PATH {
            let rn = g_n_s0.get(r)
            if str.eq(rn, "__rt") { return rt_return_kind(mth) == LK_OWNED_STR }
            let tmod = mod_resolve_alias(g_ml_cur_mod, rn)
            if tmod >= 0 {
                let nid = mod_resolve_member(tmod, mth)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    return g_ml_fn_ret_kind.get_or(mod_mangle(tmod, mth), LK_SCALAR) == LK_OWNED_STR
                }
            }
        }
        if str.eq(mth, "slice_str") { return ml_bytes_param(f, r) }
        if str.eq(mth, "finish") || str.eq(mth, "get_str") || str.eq(mth, "at_str") ||
            str.eq(mth, "to_str") || str.eq(mth, "trim") || str.eq(mth, "join")
        {
            return true
        }
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let nid = mod_resolve_local(g_ml_cur_mod, g_n_s0.get(cal))
            if nid >= 0 && g_n_kind[nid] == NK_FN {
                return g_ml_fn_ret_kind.get_or(mod_mangle(g_res_mod, g_res_name), LK_SCALAR) == LK_OWNED_STR
            }
        }
    }
    false
}

fn ml_all_returns_owned(f: i64, kind: i64, id: i64) -> bool {
    if id < 0 { return true }
    let k: i64 = g_n_kind[id]
    if k == NK_RETURN { return ml_owned_result(f, kind, g_n_i0[id]) }
    if k == NK_CLOSURE { return true }
    if k == NK_BLOCK {
        var i: i64 = 0
        while i < ast_clen(id) {
            if !ml_all_returns_owned(f, kind, ast_child(id, i)) { return false }
            i += 1
        }
        return ml_all_returns_owned(f, kind, g_n_i0[id])
    }
    if k == NK_STMT_EXPR { return ml_all_returns_owned(f, kind, g_n_i0[id]) }
    if k == NK_STMT_LET || k == NK_STMT_VAR { return ml_all_returns_owned(f, kind, g_n_i1[id]) }
    if k == NK_CATCH {
        return ml_all_returns_owned(f, kind, g_n_i0[id]) && ml_all_returns_owned(f, kind, g_n_i1[id])
    }
    if k == NK_IF {
        return ml_all_returns_owned(f, kind, g_n_i1[id]) && ml_all_returns_owned(f, kind, g_n_i2[id])
    }
    if k == NK_WHILE || k == NK_FOR { return ml_all_returns_owned(f, kind, g_n_i1[id]) }
    if k == NK_LOOP || k == NK_WITH { return ml_all_returns_owned(f, kind, g_n_i0[id]) }
    if k == NK_MATCH {
        var i: i64 = 0
        while i < ast_clen(id) {
            if !ml_all_returns_owned(f, kind, g_n_i2[ast_child(id, i)]) { return false }
            i += 1
        }
    }
    true
}

fn ml_fn_returns_owned(f: i64, kind: i64) -> bool {
    let body: i64 = g_n_i2[f]
    if body < 0 { return false }
    let saved = g_ml_cur_mod
    g_ml_cur_mod = g_n_mod[f]
    var res = false
    if (g_n_i0[f] & FN_EXPR_BODY) != 0 {
        res = ml_owned_result(f, kind, body)
    } else if g_n_kind[body] == NK_BLOCK {
        let tail: i64 = g_n_i0[body]
        if tail >= 0 {
            res = ml_owned_result(f, kind, tail) && ml_all_returns_owned(f, kind, body)
        } else if ast_clen(body) > 0 {
            let last = ast_child(body, ast_clen(body) - 1)
            if g_n_kind[last] == NK_STMT_EXPR && g_n_i0[last] >= 0 && g_n_kind[g_n_i0[last]] == NK_RETURN {
                res = ml_all_returns_owned(f, kind, body)
            }
        }
    }
    g_ml_cur_mod = saved
    res
}

pub fn ml_fn_returns_owned_str(f: i64) -> bool {
    ml_fn_returns_owned(f, LK_STR)
}

fn ml_node_uses_become(id: i64) -> bool {
    if id < 0 { return false }
    let k: i64 = g_n_kind[id]
    if k == NK_BECOME { return true }
    if k == NK_BLOCK {
        var i: i64 = 0
        while i < ast_clen(id) {
            if ml_node_uses_become(ast_child(id, i)) { return true }
            i += 1
        }
        return ml_node_uses_become(g_n_i0[id])
    }
    if k == NK_STMT_EXPR { return ml_node_uses_become(g_n_i0[id]) }
    if k == NK_IF { return ml_node_uses_become(g_n_i1[id]) || ml_node_uses_become(g_n_i2[id]) }
    if k == NK_WHILE || k == NK_FOR { return ml_node_uses_become(g_n_i1[id]) }
    if k == NK_LOOP || k == NK_WITH { return ml_node_uses_become(g_n_i0[id]) }
    if k == NK_MATCH {
        var i: i64 = 0
        while i < ast_clen(id) {
            if ml_node_uses_become(g_n_i2[ast_child(id, i)]) { return true }
            i += 1
        }
    }
    false
}

fn ml_scan_pat_bound_names(pat: i64, mut bound: StrMap) {
    if pat < 0 { return }
    let pk: i64 = g_n_kind[pat]
    if pk == NK_PAT_IDENT {
        let nm = g_n_s0.get(pat)
        if str.len(nm) > 0 && !str.eq(nm, "_") { bound.insert(nm, 1) }
        return
    }
    if pk == NK_PAT_TUPLE || pk == NK_PAT_VARIANT || pk == NK_PAT_OR {
        var i: i64 = 0
        while i < ast_clen(pat) {
            ml_scan_pat_bound_names(ast_child(pat, i), mut bound)
            i += 1
        }
    }
}

fn ml_mark_closure_free_escaped(id: i64, mut cbound: StrMap) {
    if id < 0 { return }
    let k: i64 = g_n_kind[id]
    if k == NK_PATH {
        let nm = g_n_s0.get(id)
        if !cbound.contains(nm) { g_ml_ret_vars.insert(nm, 1) }
        return
    }
    if k == NK_BLOCK {
        var i: i64 = 0
        while i < ast_clen(id) { ml_mark_closure_free_escaped(ast_child(id, i), mut cbound); i += 1 }
        ml_mark_closure_free_escaped(g_n_i0[id], mut cbound)
        return
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        ml_mark_closure_free_escaped(g_n_i1[id], mut cbound)
        let pat: i64 = g_n_i3[id]
        if pat >= 0 { ml_scan_pat_bound_names(pat, mut cbound) }
        else {
            let bn = g_n_s0.get(id)
            if str.len(bn) > 0 { cbound.insert(bn, 1) }
        }
        return
    }
    if k == NK_STMT_EXPR || k == NK_STMT_DEFER || k == NK_STMT_ASSERT ||
        k == NK_RETURN || k == NK_THROW || k == NK_BECOME || k == NK_BREAK ||
        k == NK_TRY || k == NK_COMPTIME || k == NK_HANDLE || k == NK_LOOP ||
        k == NK_WITH || k == NK_FIELD_ACCESS || k == NK_CAST || k == NK_IS
    {
        ml_mark_closure_free_escaped(g_n_i0[id], mut cbound)
        return
    }
    if k == NK_STMT_CHECK || k == NK_WHILE || k == NK_INDEX || k == NK_RANGE || k == NK_CATCH {
        ml_mark_closure_free_escaped(g_n_i0[id], mut cbound)
        ml_mark_closure_free_escaped(g_n_i1[id], mut cbound)
        return
    }
    if k == NK_FOR {
        ml_mark_closure_free_escaped(g_n_i0[id], mut cbound)
        let vn = g_n_s0.get(id)
        if str.len(vn) > 0 { cbound.insert(vn, 1) }
        ml_mark_closure_free_escaped(g_n_i1[id], mut cbound)
        return
    }
    if k == NK_CLOSURE {
        var pi: i64 = 0
        while pi < ast_clen(id) { cbound.insert(g_n_s0.get(ast_child(id, pi)), 1); pi += 1 }
        ml_mark_closure_free_escaped(g_n_i0[id], mut cbound)
        return
    }
    if k == NK_UNARY { ml_mark_closure_free_escaped(g_n_i1[id], mut cbound); return }
    if k == NK_BINARY || k == NK_ASSIGN {
        ml_mark_closure_free_escaped(g_n_i1[id], mut cbound)
        ml_mark_closure_free_escaped(g_n_i2[id], mut cbound)
        return
    }
    if k == NK_IF {
        ml_mark_closure_free_escaped(g_n_i0[id], mut cbound)
        ml_mark_closure_free_escaped(g_n_i1[id], mut cbound)
        ml_mark_closure_free_escaped(g_n_i2[id], mut cbound)
        return
    }
    if k == NK_CALL || k == NK_METHOD_CALL {
        ml_mark_closure_free_escaped(g_n_i0[id], mut cbound)
        var i: i64 = 0
        while i < ast_clen(id) { ml_mark_closure_free_escaped(g_n_i0[ast_child(id, i)], mut cbound); i += 1 }
        return
    }
    if k == NK_MATCH {
        ml_mark_closure_free_escaped(g_n_i0[id], mut cbound)
        var i: i64 = 0
        while i < ast_clen(id) {
            let arm = ast_child(id, i)
            ml_scan_pat_bound_names(g_n_i0[arm], mut cbound)
            ml_mark_closure_free_escaped(g_n_i1[arm], mut cbound)
            ml_mark_closure_free_escaped(g_n_i2[arm], mut cbound)
            i += 1
        }
        return
    }
    if k == NK_VATTR || k == NK_VNODE_TEXT || k == NK_VNODE_RAW || k == NK_VNODE_COMP ||
        k == NK_VNODE_CODE || k == NK_VNODE_STMT {
        ml_mark_closure_free_escaped(g_n_i0[id], mut cbound)
        return
    }
    if k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE || k == NK_INTERP_STR || k == NK_VIEW ||
        k == NK_VNODE_ELEM || k == NK_VNODE_IF || k == NK_VNODE_FOR {
        if k == NK_VNODE_IF || k == NK_VNODE_FOR { ml_mark_closure_free_escaped(g_n_i0[id], mut cbound) }
        var i: i64 = 0
        while i < ast_clen(id) {
            let ch = ast_child(id, i)
            if g_n_kind[ch] == NK_ARG { ml_mark_closure_free_escaped(g_n_i0[ch], mut cbound) }
            else { ml_mark_closure_free_escaped(ch, mut cbound) }
            i += 1
        }
    }
}

fn ml_scan_returned_vars(id: i64) {
    if id < 0 { return }
    let k: i64 = g_n_kind[id]
    // Event handlers installed in a UI tree may outlive the render function.
    // Reach closures nested under elements and conditional/loop children.
    if k == NK_VIEW || k == NK_VNODE_ELEM || k == NK_VNODE_IF || k == NK_VNODE_FOR {
        if k == NK_VNODE_IF || k == NK_VNODE_FOR { ml_scan_returned_vars(g_n_i0[id]) }
        var i = 0
        while i < ast_clen(id) { ml_scan_returned_vars(ast_child(id, i)); i += 1 }
        return
    }
    if k == NK_VATTR || k == NK_VNODE_STMT || k == NK_VNODE_COMP || k == NK_VNODE_TEXT || k == NK_VNODE_RAW {
        ml_scan_returned_vars(g_n_i0[id])
        return
    }
    if k == NK_BLOCK {
        var i: i64 = 0
        while i < ast_clen(id) { ml_scan_returned_vars(ast_child(id, i)); i += 1 }
        let t: i64 = g_n_i0[id]
        if t >= 0 {
            if g_n_kind[t] == NK_PATH { g_ml_ret_vars.insert(g_n_s0.get(t), 1) }
            ml_scan_returned_vars(t)
        }
        return
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        let init_e: i64 = g_n_i1[id]
        if init_e >= 0 && g_n_kind[init_e] == NK_PATH { g_ml_ret_vars.insert(g_n_s0.get(init_e), 1) }
        ml_scan_returned_vars(init_e)
        return
    }
    if k == NK_STMT_EXPR || k == NK_STMT_DEFER { ml_scan_returned_vars(g_n_i0[id]); return }
    if k == NK_CLOSURE {
        var cbound = StrMap.with_capacity(8)
        var pi: i64 = 0
        while pi < ast_clen(id) { cbound.insert(g_n_s0.get(ast_child(id, pi)), 1); pi += 1 }
        ml_mark_closure_free_escaped(g_n_i0[id], mut cbound)
        ml_scan_returned_vars(g_n_i0[id])
        return
    }
    if k == NK_METHOD_CALL || k == NK_CALL {
        ml_scan_returned_vars(g_n_i0[id])
        var i: i64 = 0
        while i < ast_clen(id) {
            let arg = ast_child(id, i)
            let aval: i64 = g_n_i0[arg]
            if g_n_i1[arg] == PM_TAKE && aval >= 0 && g_n_kind[aval] == NK_PATH {
                g_ml_ret_vars.insert(g_n_s0.get(aval), 1)
            }
            ml_scan_returned_vars(aval)
            i += 1
        }
        return
    }
    if k == NK_STMT_CHECK { ml_scan_returned_vars(g_n_i0[id]); ml_scan_returned_vars(g_n_i1[id]); return }
    if k == NK_RETURN || k == NK_THROW || k == NK_BREAK {
        let rv: i64 = g_n_i0[id]
        if rv >= 0 {
            if g_n_kind[rv] == NK_PATH { g_ml_ret_vars.insert(g_n_s0.get(rv), 1) }
            ml_scan_returned_vars(rv)
        }
        return
    }
    if k == NK_UNARY && g_n_i0[id] == UOP_TAKE {
        let inn: i64 = g_n_i1[id]
        if inn >= 0 && g_n_kind[inn] == NK_PATH { g_ml_ret_vars.insert(g_n_s0.get(inn), 1) }
        return
    }
    if k == NK_IF {
        ml_scan_returned_vars(g_n_i0[id])
        ml_scan_returned_vars(g_n_i1[id])
        ml_scan_returned_vars(g_n_i2[id])
        return
    }
    if k == NK_WHILE || k == NK_FOR {
        ml_scan_returned_vars(g_n_i0[id])
        ml_scan_returned_vars(g_n_i1[id])
        return
    }
    if k == NK_LOOP || k == NK_WITH { ml_scan_returned_vars(g_n_i0[id]); return }
    if k == NK_MATCH {
        var i: i64 = 0
        while i < ast_clen(id) { ml_scan_returned_vars(g_n_i2[ast_child(id, i)]); i += 1 }
        return
    }
    if k == NK_ASSIGN {
        let val: i64 = g_n_i2[id]
        if val >= 0 && g_n_kind[val] == NK_PATH { g_ml_ret_vars.insert(g_n_s0.get(val), 1) }
        ml_scan_returned_vars(val)
        return
    }
    if k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE {
        var i: i64 = 0
        while i < ast_clen(id) {
            var ch = ast_child(id, i)
            if g_n_kind[ch] == NK_ARG { ch = g_n_i0[ch] }
            if ch >= 0 && g_n_kind[ch] == NK_PATH { g_ml_ret_vars.insert(g_n_s0.get(ch), 1) }
            ml_scan_returned_vars(ch)
            i += 1
        }
    }
}

// ===========================================================================
// 8. Field Load/Store, Arithmetic (Checked & DBM Div0), and Float Ops
// ===========================================================================

fn ml_emit_field_load(mut m: MirMod, bp: i64, off: i64, ftag: i64, field_lk: i64) -> i64 {
    let ptr = ml_ensure_ty(mut m, bp, MT_PTR)
    if ftag == FT_F32 {
        let f = mir_new_vreg(mut m, MT_F32)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_F32, MW_F32, f, ptr, -1, -1, off)
        let d = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F32_TO_F64, MT_F64, 0, d, f, -1, -1, 0)
        return d
    }
    if ftag == FT_F64 {
        let d = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_F64, MW_F64, d, ptr, -1, -1, off)
        return d
    }
    let mw = ml_ftag_to_mw(ftag)
    var rty = MT_I64
    if ftag == FT_BOOL { rty = MT_BOOL }
    else if ftag == FT_I64 && ml_lk_to_mty(field_lk) == MT_PTR { rty = MT_PTR }
    let r = mir_new_vreg(mut m, rty)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, rty, mw, r, ptr, -1, -1, off)
    r
}

fn ml_emit_field_store(mut m: MirMod, bp: i64, off: i64, ftag: i64, val: i64) {
    if g_ml_terminated != 0 { return }
    let ptr = ml_ensure_ty(mut m, bp, MT_PTR)
    if ftag == FT_F32 {
        let f = ml_ensure_ty(mut m, val, MT_F32)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_F32, -1, ptr, f, -1, off)
        return
    }
    if ftag == FT_F64 {
        let d = ml_ensure_ty(mut m, val, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_F64, -1, ptr, d, -1, off)
        return
    }
    let mw = ml_ftag_to_mw(ftag)
    let iv = ml_ensure_ty(mut m, val, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, mw, -1, ptr, iv, -1, off)
}

fn ml_emit_arith_op(mut m: MirMod, op: i64, l0: i64, r0: i64) -> i64 {
    let l = ml_ensure_ty(mut m, l0, MT_I64)
    let r = ml_ensure_ty(mut m, r0, MT_I64)
    var mop = MOP_ADD
    var ovf_op = MOP_SADD_OVF
    if op == BOP_SUB { mop = MOP_SUB; ovf_op = MOP_SSUB_OVF }
    else if op == BOP_MUL { mop = MOP_MUL; ovf_op = MOP_SMUL_OVF }

    if g_ml_checked_arith != 0 && !str.starts_with(g_mod_key.get(g_ml_cur_mod), "std.rt_") {
        let ovf = mir_new_vreg(mut m, MT_BOOL)
        let _ = mir_emit(mut m, g_ml_cur_bb, ovf_op, MT_BOOL, 0, ovf, l, r, -1, 0)
        let trap_bb = mir_add_bb(mut m, g_ml_fid)
        let ok_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br(mut m, ovf, trap_bb, ok_bb)
        ml_switch_bb(trap_bb)
        ml_emit_trap(mut m, "overflow", "signed integer overflow")
        ml_switch_bb(ok_bb)
    }
    let out = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, mop, MT_I64, 0, out, l, r, -1, 0)
    out
}

fn ml_emit_div_or_mod(mut m: MirMod, op: i64, l0: i64, r0: i64, span_key: i64) -> i64 {
    let l = ml_ensure_ty(mut m, l0, MT_I64)
    let r = ml_ensure_ty(mut m, r0, MT_I64)
    if g_proved_div0.contains(span_key) {
        g_ml_elided_div0 += 1
    } else {
        let z = ml_const_i64(mut m, 0)
        let trap_bb = mir_add_bb(mut m, g_ml_fid)
        let ok_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_EQ, r, z, trap_bb, ok_bb)
        ml_switch_bb(trap_bb)
        ml_emit_trap(mut m, "div_by_zero", "division by zero")
        ml_switch_bb(ok_bb)
    }
    let out = mir_new_vreg(mut m, MT_I64)
    let mop = if op == BOP_MOD { MOP_SREM } else { MOP_SDIV }
    let _ = mir_emit(mut m, g_ml_cur_bb, mop, MT_I64, 0, out, l, r, -1, 0)
    out
}

fn ml_emit_float_arith(mut m: MirMod, op: i64, l: i64, lk: i64, r: i64, rk: i64) -> i64 {
    let ld = ml_to_f64_numeric(mut m, l, lk)
    let rd = ml_to_f64_numeric(mut m, r, rk)
    var mop = MOP_FADD
    if op == BOP_SUB { mop = MOP_FSUB }
    else if op == BOP_MUL { mop = MOP_FMUL }
    else if op == BOP_DIV { mop = MOP_FDIV }
    let out = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, g_ml_cur_bb, mop, MT_F64, 0, out, ld, rd, -1, 0)
    out
}

fn ml_emit_float_cmp(mut m: MirMod, op: i64, l: i64, lk: i64, r: i64, rk: i64) -> i64 {
    let ld = ml_to_f64_numeric(mut m, l, lk)
    let rd = ml_to_f64_numeric(mut m, r, rk)
    var cc = CC_EQ
    if op == BOP_NE { cc = CC_NE }
    else if op == BOP_LT { cc = CC_SLT }
    else if op == BOP_LE { cc = CC_SLE }
    else if op == BOP_GT { cc = CC_SGT }
    else if op == BOP_GE { cc = CC_SGE }
    let out = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_FCMP, MT_BOOL, cc, out, ld, rd, -1, 0)
    out
}

fn ml_emit_compound_op(mut m: MirMod, aop: i64, cur: i64, rhs: i64, span_key: i64) -> i64 {
    if aop == AOP_ADD { return ml_emit_arith_op(mut m, BOP_ADD, cur, rhs) }
    if aop == AOP_SUB { return ml_emit_arith_op(mut m, BOP_SUB, cur, rhs) }
    if aop == AOP_MUL { return ml_emit_arith_op(mut m, BOP_MUL, cur, rhs) }
    if aop == AOP_DIV { return ml_emit_div_or_mod(mut m, BOP_DIV, cur, rhs, span_key) }
    if aop == AOP_MOD { return ml_emit_div_or_mod(mut m, BOP_MOD, cur, rhs, span_key) }
    let l = ml_ensure_ty(mut m, cur, MT_I64)
    let r = ml_ensure_ty(mut m, rhs, MT_I64)
    var mop = MOP_AND
    if aop == AOP_BITOR { mop = MOP_OR }
    else if aop == AOP_BITXOR { mop = MOP_XOR }
    else if aop == AOP_SHL { mop = MOP_SHL }
    else if aop == AOP_SHR { mop = MOP_ASHR }
    let out = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, mop, MT_I64, 0, out, l, r, -1, 0)
    out
}

// ===========================================================================
// 9. Low-Level Hardware & OS Intrinsics (`__sys`, `__mem`, `__atomic`, `__cpu`, `__rt`)
// ===========================================================================

fn ml_emit_sys_intrinsic(mut m: MirMod, mth: str, call_e: i64) -> i64 {
    let nargs = ast_clen(call_e)
    if str.eq(mth, "clone") && nargs == 5 {
        let nr = ml_const_i64(mut m, 56)
        var args = Vec[i64].with_capacity(6)
        var i = 0
        while i < nargs {
            let v = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, i)]), MT_I64)
            args.push(v)
            if i == 2 { args.push(v) }
            i += 1
        }
        let dst = mir_new_vreg(mut m, MT_I64)
        let iid = mir_emit_call(mut m, g_ml_cur_bb, MOP_SYSCALL, MT_I64, dst, nr, 0, args)
        m.in_sub[iid] = 1
        g_ml_has_call = 1
        return dst
    }
    if nargs < 1 { return ml_error(mut m, call_e, "missing syscall number") }
    g_ml_has_call = 1
    let nr = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
    if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
    var sargs = Vec[i64].with_capacity(nargs - 1)
    var i: i64 = 1
    while i < nargs {
        let av = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, i)])
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        sargs.push(ml_ensure_ty(mut m, av, MT_I64))
        i += 1
    }
    let dst = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_SYSCALL, MT_I64, dst, nr, 0, sargs)
    dst
}

fn ml_mem_addr_disp(mut m: MirMod, addr_e: i64, off_e: i64, mut out_disp: Vec[i64]) -> i64 {
    let av = ml_ensure_ty(mut m, ml_emit_expr(mut m, addr_e), MT_PTR)
    if g_ml_terminated != 0 { out_disp[0] = 0; return av }
    if off_e < 0 {
        out_disp[0] = 0
        return av
    }
    if ml_is_const_int_expr(off_e) {
        out_disp[0] = ml_eval_const_i64(off_e)
        return av
    }
    let ov = ml_ensure_ty(mut m, ml_emit_expr(mut m, off_e), MT_I64)
    if g_ml_terminated != 0 { out_disp[0] = 0; return av }
    let ptr = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ptr, av, ov, 1, 0)
    out_disp[0] = 0
    ptr
}

fn ml_emit_mem_intrinsic(mut m: MirMod, mth: str, call_e: i64) -> i64 {
    let nargs = ast_clen(call_e)

    if str.eq(mth, "stack_alloc") && nargs == 1 {
        let arg = g_n_i0[ast_child(call_e, 0)]
        let size = ml_eval_const_i64(arg)
        if size <= 0 || size > 1048576 {
            return ml_error(mut m, call_e, "stack_alloc needs a positive constant byte count up to 1 MiB")
        }
        return ml_ensure_ty(mut m, ml_alloc_slot(mut m, size, 16), MT_I64)
    }

    // The first two fields of every closure retain the {entry, env} ABI.
    // A capturing closure also carries its exact, compiler-computed payload
    // length, allowing async owners to make an independent snapshot.
    if str.eq(mth, "closure_size") && nargs == 1 {
        let cl = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        return ml_emit_field_load(mut m, cl, 16, FT_I64, LK_SCALAR)
    }
    // `__mem.ptr_of(val)` -> identity i64 bitcast
    if str.eq(mth, "addr_of") && nargs == 1 {
        let arg = g_n_i0[ast_child(call_e, 0)]
        if g_n_kind[arg] == NK_PATH && ml_loc_find(g_n_s0.get(arg)) < 0 {
            let nid = mod_resolve_local(g_ml_cur_mod, g_n_s0.get(arg))
            if nid >= 0 && g_n_kind[nid] == NK_FN {
                let fid = ml_queue_fn(mut m, mod_mangle(g_res_mod, g_res_name))
                if fid >= 0 { return ml_const_fn(mut m, fid) }
            }
        }
        let addr = ml_emit_place_addr(mut m, arg)
        if addr >= 0 { return ml_ensure_ty(mut m, addr, MT_I64) }
        return ml_error(mut m, call_e, "expected addressable value")
    }
    if (str.eq(mth, "ptr_of") || str.eq(mth, "str_ptr")) && nargs >= 1 {
        let v = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        return ml_ensure_ty(mut m, v, MT_I64)
    }

    // `__mem.str_from_ptr(addr)` -> zero-cost identity ptr typed as str
    if str.eq(mth, "str_from_ptr") && nargs >= 1 {
        let v = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_PTR, 0) }
        return ml_ensure_ty(mut m, v, MT_PTR)
    }

    // `__mem.call_closure0..6(clos, a0..aN)` -> load fn_ptr + env_ptr, emit MOP_CALL_IND
    if str.starts_with(mth, "call_closure") && nargs >= 1 {
        g_ml_has_call = 1
        let clp = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_PTR)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let fnp = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, fnp, clp, -1, -1, 0)
        let envp = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, envp, clp, -1, -1, 8)
        var cargs = Vec[i64].with_capacity(nargs)
        cargs.push(envp)
        var i: i64 = 1
        while i < nargs {
            let av = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, i)])
            if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
            cargs.push(ml_ensure_ty(mut m, av, MT_I64))
            i += 1
        }
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL_IND, MT_I64, dst, fnp, 0, cargs)
        return dst
    }

    // `__mem.call_fn_ptr0..8(fn_ptr, a0..aN)` -> direct indirect call MOP_CALL_IND
    // Foreign calls retain the register class of each floating point argument.
    let foreign = str.eq(mth, "foreign_i64") || str.eq(mth, "foreign_f64")
    if (str.starts_with(mth, "call_fn_ptr") || foreign) && nargs >= 1 {
        g_ml_has_call = 1
        let fnp = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_PTR)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        var cargs = Vec[i64].with_capacity(nargs - 1)
        var i: i64 = 1
        while i < nargs {
            let av = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, i)])
            if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
            if foreign && m.vreg_ty[av] == MT_F64 { cargs.push(av) }
            else { cargs.push(ml_ensure_ty(mut m, av, MT_I64)) }
            i += 1
        }
        let result = if str.eq(mth, "foreign_f64") { MT_F64 } else { MT_I64 }
        let dst = mir_new_vreg(mut m, result)
        let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL_IND, result, dst, fnp, 0, cargs)
        return dst
    }

    // `__mem.memcpy` / `memmove` / `memset`
    if (str.eq(mth, "memcpy") || str.eq(mth, "memmove") || str.eq(mth, "memset")) && nargs >= 3 {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_PTR)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let b_ty = if str.eq(mth, "memset") { MT_I64 } else { MT_PTR }
        let b = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)]), b_ty)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let c = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 2)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        var op = MOP_MEMCPY
        if str.eq(mth, "memmove") { op = MOP_MEMMOVE }
        else if str.eq(mth, "memset") { op = MOP_MEMSET }
        let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_VOID, 0, -1, a, b, c, 0)
        return ml_const_i64(mut m, 0)
    }

    if str.eq(mth, "prefetch") && nargs >= 1 {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_PTR)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        var rw: i64 = 0
        if nargs >= 2 { rw = ml_eval_const_i64(g_n_i0[ast_child(call_e, 1)]) }
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_PREFETCH, MT_VOID, rw, -1, a, -1, -1, 0)
        return ml_const_i64(mut m, 0)
    }

    // SIMD raw-pointer loads: `__mem.load_u8x16/u8x32/i32x4/i32x8(addr [, off])`
    if (str.eq(mth, "load_u8x16") || str.eq(mth, "load_u8x32") ||
        str.eq(mth, "load_i32x4") || str.eq(mth, "load_i32x8")) && nargs >= 1
    {
        var vty: i64 = MT_V128
        var vsub: i64 = VSUB_U8X16
        if str.eq(mth, "load_u8x32") { vty = MT_V256; vsub = VSUB_U8X32 }
        else if str.eq(mth, "load_i32x4") { vty = MT_V128; vsub = VSUB_I32X4 }
        else if str.eq(mth, "load_i32x8") { vty = MT_V256; vsub = VSUB_I32X8 }
        var disp_box = Vec[i64].zeroed(1)
        let off_e = if nargs >= 2 { g_n_i0[ast_child(call_e, 1)] } else { -1 }
        let ptr = ml_mem_addr_disp(mut m, g_n_i0[ast_child(call_e, 0)], off_e, mut disp_box)
        if g_ml_terminated != 0 { return ml_zero_val(mut m, vty, vsub) }
        let dst = mir_new_vreg(mut m, vty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VLOAD, vty, vsub, dst, ptr, -1, -1, disp_box[0])
        return dst
    }

    // SIMD raw-pointer stores: `__mem.store_u8x16/u8x32/i32x4/i32x8(addr, [off,] val)`
    if (str.eq(mth, "store_u8x16") || str.eq(mth, "store_u8x32") ||
        str.eq(mth, "store_i32x4") || str.eq(mth, "store_i32x8")) && nargs >= 2
    {
        var vsub: i64 = VSUB_U8X16
        if str.eq(mth, "store_u8x32") { vsub = VSUB_U8X32 }
        else if str.eq(mth, "store_i32x4") { vsub = VSUB_I32X4 }
        else if str.eq(mth, "store_i32x8") { vsub = VSUB_I32X8 }
        var disp_box = Vec[i64].zeroed(1)
        let off_e = if nargs >= 3 { g_n_i0[ast_child(call_e, 1)] } else { -1 }
        let val_e = if nargs >= 3 { g_n_i0[ast_child(call_e, 2)] } else { g_n_i0[ast_child(call_e, 1)] }
        let ptr = ml_mem_addr_disp(mut m, g_n_i0[ast_child(call_e, 0)], off_e, mut disp_box)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let val = ml_emit_expr(mut m, val_e)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSTORE, MT_VOID, vsub, -1, ptr, val, -1, disp_box[0])
        return ml_const_i64(mut m, 0)
    }

    // Loads: `__mem.load_u8/i8/u16/i16/u32/i32/i64/u64/ptr/f32/f64(addr [, off])`
    if str.starts_with(mth, "load_") && nargs >= 1 {
        var mw: i64 = MW_I64
        var rty: i64 = MT_I64
        if str.eq(mth, "load_u8") { mw = MW_U8 }
        else if str.eq(mth, "load_i8") { mw = MW_I8 }
        else if str.eq(mth, "load_u16") { mw = MW_U16 }
        else if str.eq(mth, "load_i16") { mw = MW_I16 }
        else if str.eq(mth, "load_u32") { mw = MW_U32 }
        else if str.eq(mth, "load_i32") { mw = MW_I32 }
        else if str.eq(mth, "load_ptr") { mw = MW_I64; rty = MT_PTR }
        else if str.eq(mth, "load_f32") { mw = MW_F32; rty = MT_F32 }
        else if str.eq(mth, "load_f64") { mw = MW_F64; rty = MT_F64 }
        var disp_box = Vec[i64].zeroed(1)
        let off_e = if nargs >= 2 { g_n_i0[ast_child(call_e, 1)] } else { -1 }
        let ptr = ml_mem_addr_disp(mut m, g_n_i0[ast_child(call_e, 0)], off_e, mut disp_box)
        if g_ml_terminated != 0 { return ml_zero_val(mut m, rty, 0) }
        let dst = mir_new_vreg(mut m, rty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, rty, mw, dst, ptr, -1, -1, disp_box[0])
        return dst
    }

    // Stores: `__mem.store_u8/i8/u16/i16/u32/i32/i64/u64/ptr/f32/f64(addr, [off,] val)`
    if str.starts_with(mth, "store_") && nargs >= 2 {
        var mw: i64 = MW_I64
        var vty: i64 = MT_I64
        if str.eq(mth, "store_u8") { mw = MW_U8 }
        else if str.eq(mth, "store_i8") { mw = MW_I8 }
        else if str.eq(mth, "store_u16") { mw = MW_U16 }
        else if str.eq(mth, "store_i16") { mw = MW_I16 }
        else if str.eq(mth, "store_u32") { mw = MW_U32 }
        else if str.eq(mth, "store_i32") { mw = MW_I32 }
        else if str.eq(mth, "store_f32") { mw = MW_F32; vty = MT_F32 }
        else if str.eq(mth, "store_f64") { mw = MW_F64; vty = MT_F64 }
        var disp_box = Vec[i64].zeroed(1)
        let off_e = if nargs >= 3 { g_n_i0[ast_child(call_e, 1)] } else { -1 }
        let val_e = if nargs >= 3 { g_n_i0[ast_child(call_e, 2)] } else { g_n_i0[ast_child(call_e, 1)] }
        let ptr = ml_mem_addr_disp(mut m, g_n_i0[ast_child(call_e, 0)], off_e, mut disp_box)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let raw_v = ml_emit_expr(mut m, val_e)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let val = ml_ensure_ty(mut m, raw_v, vty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, mw, -1, ptr, val, -1, disp_box[0])
        return ml_const_i64(mut m, 0)
    }

    ml_error(mut m, call_e, str.concat("unsupported __mem.", mth))
}

fn ml_emit_atomic_intrinsic(mut m: MirMod, mth: str, call_e: i64) -> i64 {
    let nargs = ast_clen(call_e)
    if str.eq(mth, "fence") {
        var ord: i64 = 0
        if nargs >= 1 { ord = ml_eval_const_i64(g_n_i0[ast_child(call_e, 0)]) }
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_FENCE, MT_VOID, ord, -1, -1, -1, -1, 0)
        return ml_const_i64(mut m, 0)
    }
    if str.eq(mth, "pause") {
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_PAUSE, MT_VOID, 0, -1, -1, -1, -1, 0)
        return ml_const_i64(mut m, 0)
    }
    if str.eq(mth, "load") && nargs >= 1 {
        let ptr = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_PTR)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        var ord: i64 = 0
        if nargs >= 2 { ord = ml_eval_const_i64(g_n_i0[ast_child(call_e, 1)]) }
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ATOMIC_LOAD, MT_I64, ord, dst, ptr, -1, -1, 0)
        return dst
    }
    if str.eq(mth, "store") && nargs >= 2 {
        let ptr = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_PTR)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let val = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        var ord: i64 = 0
        if nargs >= 3 { ord = ml_eval_const_i64(g_n_i0[ast_child(call_e, 2)]) }
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ATOMIC_STORE, MT_VOID, ord, -1, ptr, val, -1, 0)
        return ml_const_i64(mut m, 0)
    }
    if str.eq(mth, "cas") && nargs >= 3 {
        let ptr = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_PTR)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let exp = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let des = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 2)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let dst = mir_new_vreg(mut m, MT_BOOL)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ATOMIC_CAS, MT_BOOL, 0, dst, ptr, exp, des, 0)
        return dst
    }
    if nargs >= 2 {
        var op: i64 = -1
        if str.eq(mth, "xadd") || str.eq(mth, "fetch_add") { op = MOP_ATOMIC_XADD }
        else if str.eq(mth, "xchg") || str.eq(mth, "swap") { op = MOP_ATOMIC_XCHG }
        else if str.eq(mth, "and") || str.eq(mth, "fetch_and") { op = MOP_ATOMIC_AND }
        else if str.eq(mth, "or") || str.eq(mth, "fetch_or") { op = MOP_ATOMIC_OR }
        else if str.eq(mth, "xor") || str.eq(mth, "fetch_xor") { op = MOP_ATOMIC_XOR }
        if op >= 0 {
            let ptr = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_PTR)
            if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
            let val = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)]), MT_I64)
            if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
            let dst = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_I64, 0, dst, ptr, val, -1, 0)
            return dst
        }
    }
    ml_error(mut m, call_e, str.concat("unsupported __atomic.", mth))
}

fn ml_emit_cpu_intrinsic(mut m: MirMod, mth: str, call_e: i64) -> i64 {
    if str.eq(mth, "thread_ptr") { return ml_thread_ptr(mut m) }
    let nargs = ast_clen(call_e)

    if str.eq(mth, "set_thread_ptr") && nargs == 1 {
        let base = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SET_THREAD_PTR, MT_VOID, 0, -1, base, -1, -1, 0)
        return ml_const_i64(mut m, 0)
    }
    if str.eq(mth, "rdtsc") {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_RDTSC, MT_I64, 0, dst, -1, -1, -1, 0)
        return dst
    }
    if str.eq(mth, "fiber_swap") && nargs >= 2 {
        let old_p = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_PTR)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let new_sp = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)]), MT_PTR)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_FIBER_SWAP, MT_VOID, 0, -1, old_p, new_sp, -1, 0)
        return ml_const_i64(mut m, 0)
    }
    if str.eq(mth, "cpuid") && nargs >= 1 {
        let leaf = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        var subleaf: i64 = -1
        var out_copy: i64 = -1
        if nargs >= 2 {
            subleaf = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)]), MT_I64)
            if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        }
        if nargs >= 3 {
            let out_p = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 2)]), MT_PTR)
            if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
            // Anchor `out_p` via MOP_COPY (mask=1) so mir_mem2reg always keeps `out_copy` live!
            out_copy = mir_new_vreg(mut m, MT_PTR)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_COPY, MT_PTR, 0, out_copy, out_p, -1, -1, 0)
        }
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CPUID, MT_I64, 0, dst, leaf, subleaf, out_copy, 0)
        return dst
    }

    // CRC32
    if (str.eq(mth, "crc32_u64") || str.eq(mth, "crc32_u8")) && nargs >= 2 {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let b = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let op = if str.eq(mth, "crc32_u64") { MOP_CRC32_U64 } else { MOP_CRC32_U8 }
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_I64, 0, dst, a, b, -1, 0)
        return dst
    }

    // AES-NI / PCLMULQDQ / SHA-NI
    if (str.eq(mth, "aesenc") || str.eq(mth, "aesenclast") || str.eq(mth, "sha256msg1") || str.eq(mth, "sha256msg2")) && nargs >= 2 {
        let a = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_U8X16) }
        let b = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_U8X16) }
        var op = MOP_AESENC
        if str.eq(mth, "aesenclast") { op = MOP_AESENCLAST }
        else if str.eq(mth, "sha256msg1") { op = MOP_SHA256MSG1 }
        else if str.eq(mth, "sha256msg2") { op = MOP_SHA256MSG2 }
        let dst = mir_new_vreg(mut m, MT_V128)
        let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_V128, 0, dst, a, b, -1, 0)
        return dst
    }
    if str.eq(mth, "aeskeygen") && nargs >= 2 {
        let a = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_U8X16) }
        let rcon = ml_eval_const_i64(g_n_i0[ast_child(call_e, 1)])
        let dst = mir_new_vreg(mut m, MT_V128)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_AESKEYGEN, MT_V128, 0, dst, a, -1, -1, rcon)
        return dst
    }
    if str.eq(mth, "pclmul") && nargs >= 3 {
        let a = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_U8X16) }
        let b = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_U8X16) }
        let imm = ml_eval_const_i64(g_n_i0[ast_child(call_e, 2)])
        let dst = mir_new_vreg(mut m, MT_V128)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_PCLMUL, MT_V128, 0, dst, a, b, -1, imm)
        return dst
    }
    if str.eq(mth, "sha256rnds2") && nargs >= 2 {
        let s0 = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_I32X4) }
        let s1 = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_I32X4) }
        var wk: i64 = -1
        if nargs >= 3 {
            wk = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 2)])
            if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_I32X4) }
        }
        let dst = mir_new_vreg(mut m, MT_V128)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SHA256RNDS2, MT_V128, 0, dst, s0, s1, wk, 0)
        return dst
    }
    if str.eq(mth, "arm64_sha256su0") && nargs >= 2 {
        let a = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_I32X4) }
        let b = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_I32X4) }
        let dst = mir_new_vreg(mut m, MT_V128)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SHA256MSG1, MT_V128, VSUB_I32X4, dst, a, b, -1, 1)
        return dst
    }
    if (str.eq(mth, "arm64_sha256h") || str.eq(mth, "arm64_sha256h2") || str.eq(mth, "arm64_sha256su1")) && nargs >= 3 {
        let a = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_I32X4) }
        let b = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_I32X4) }
        let c = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 2)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_I32X4) }
        let mode = if str.eq(mth, "arm64_sha256h") { 1 } else if str.eq(mth, "arm64_sha256h2") { 2 } else { 3 }
        let dst = mir_new_vreg(mut m, MT_V128)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SHA256RNDS2, MT_V128, VSUB_I32X4, dst, a, b, c, mode)
        return dst
    }
    if str.eq(mth, "x64_pshufd") && nargs >= 2 {
        let a = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_I32X4) }
        let imm = ml_eval_const_i64(g_n_i0[ast_child(call_e, 1)])
        let dst = mir_new_vreg(mut m, MT_V128)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSHUF, MT_V128, VSUB_I32X4, dst, a, -1, -1, imm)
        return dst
    }
    if str.eq(mth, "x64_palignr") && nargs >= 3 {
        let a = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_I32X4) }
        let b = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_I32X4) }
        let imm = ml_eval_const_i64(g_n_i0[ast_child(call_e, 2)])
        let dst = mir_new_vreg(mut m, MT_V128)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSHUF, MT_V128, VSUB_I64X2, dst, a, b, -1, imm)
        return dst
    }
    if (str.eq(mth, "x64_mulhuw") || str.eq(mth, "x64_mullw") ||
        str.eq(mth, "x64_maddubsw") || str.eq(mth, "x64_maddwd")) && nargs >= 2
    {
        let a = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V256, VSUB_U8X32) }
        let b = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V256, VSUB_U8X32) }
        let dst = mir_new_vreg(mut m, MT_V256)
        if str.eq(mth, "x64_mulhuw") {
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VMUL, MT_V256, VSUB_U8X32, dst, a, b, -1, 2)
        } else if str.eq(mth, "x64_mullw") {
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VMUL, MT_V256, VSUB_U8X32, dst, a, b, -1, 1)
        } else if str.eq(mth, "x64_maddubsw") {
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VMADDUBSW, MT_V256, VSUB_U8X32, dst, a, b, -1, 1)
        } else {
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VMADDWD, MT_V256, VSUB_U8X32, dst, a, b, -1, 1)
        }
        return dst
    }
    if (str.eq(mth, "x64_lo128") || str.eq(mth, "x64_hi128")) && nargs >= 1 {
        let a = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_V128, VSUB_U8X16) }
        let lane = if str.eq(mth, "x64_hi128") { 1 } else { 0 }
        let dst = mir_new_vreg(mut m, MT_V128)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSHUF, MT_V128, VSUB_I64X4, dst, a, -1, -1, lane)
        return dst
    }

    // Integer Bit Manipulation
    if (str.eq(mth, "clz") || str.eq(mth, "ctz") || str.eq(mth, "popcnt") ||
        str.eq(mth, "bswap64") || str.eq(mth, "bswap32") || str.eq(mth, "bswap16")) && nargs >= 1
    {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        var op = MOP_CLZ
        var sub: i64 = 0
        if str.eq(mth, "ctz") { op = MOP_CTZ }
        else if str.eq(mth, "popcnt") { op = MOP_POPCNT }
        else if str.eq(mth, "bswap64") { op = MOP_BSWAP; sub = 8 }
        else if str.eq(mth, "bswap32") { op = MOP_BSWAP; sub = 4 }
        else if str.eq(mth, "bswap16") { op = MOP_BSWAP; sub = 2 }
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_I64, sub, dst, a, -1, -1, 0)
        return dst
    }
    if (str.eq(mth, "rotl") || str.eq(mth, "rotr") || str.eq(mth, "mul_u128_hi")) && nargs >= 2 {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let b = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        var op = MOP_ROTL
        if str.eq(mth, "rotr") { op = MOP_ROTR }
        else if str.eq(mth, "mul_u128_hi") { op = MOP_MULHI_U }
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_I64, 0, dst, a, b, -1, 0)
        return dst
    }

    // Float Bitcasts & FP16
    if str.eq(mth, "f64_to_bits") && nargs >= 1 {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_F64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_BITS, MT_I64, 0, dst, a, -1, -1, 0)
        return dst
    }
    if str.eq(mth, "bits_to_f64") && nargs >= 1 {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_f64_bits(mut m, 0) }
        let dst = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BITS_TO_F64, MT_F64, 0, dst, a, -1, -1, 0)
        return dst
    }
    if str.eq(mth, "f32_to_bits") && nargs >= 1 {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_F32)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F32_TO_BITS, MT_I64, 0, dst, a, -1, -1, 0)
        return dst
    }
    if str.eq(mth, "bits_to_f32") && nargs >= 1 {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_f64_bits(mut m, 0) }
        let f = mir_new_vreg(mut m, MT_F32)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BITS_TO_F32, MT_F32, 0, f, a, -1, -1, 0)
        return f
    }
    if str.eq(mth, "f16_to_f32") && nargs >= 1 {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_f64_bits(mut m, 0) }
        let f = mir_new_vreg(mut m, MT_F32)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F16_TO_F32, MT_F32, 0, f, a, -1, -1, 0)
        return f
    }
    if str.eq(mth, "f32_to_f16") && nargs >= 1 {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_F32)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F32_TO_F16, MT_I64, 0, dst, a, -1, -1, 0)
        return dst
    }

    // Float Hardware Math
    if (str.eq(mth, "sqrt") || str.eq(mth, "fabs") || str.eq(mth, "floor") ||
        str.eq(mth, "ceil") || str.eq(mth, "round") || str.eq(mth, "trunc")) && nargs >= 1
    {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_F64)
        if g_ml_terminated != 0 { return ml_const_f64_bits(mut m, 0) }
        var op = MOP_FSQRT
        if str.eq(mth, "fabs") { op = MOP_FABS }
        else if str.eq(mth, "floor") { op = MOP_FFLOOR }
        else if str.eq(mth, "ceil") { op = MOP_FCEIL }
        else if str.eq(mth, "round") { op = MOP_FROUND }
        else if str.eq(mth, "trunc") { op = MOP_FTRUNC }
        let dst = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_F64, 0, dst, a, -1, -1, 0)
        return dst
    }
    if (str.eq(mth, "fmin") || str.eq(mth, "fmax")) && nargs >= 2 {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_F64)
        if g_ml_terminated != 0 { return ml_const_f64_bits(mut m, 0) }
        let b = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)]), MT_F64)
        if g_ml_terminated != 0 { return ml_const_f64_bits(mut m, 0) }
        let op = if str.eq(mth, "fmin") { MOP_FMIN } else { MOP_FMAX }
        let dst = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_F64, 0, dst, a, b, -1, 0)
        return dst
    }
    if str.eq(mth, "fma") && nargs >= 3 {
        let a = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_F64)
        if g_ml_terminated != 0 { return ml_const_f64_bits(mut m, 0) }
        let b = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)]), MT_F64)
        if g_ml_terminated != 0 { return ml_const_f64_bits(mut m, 0) }
        let c = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 2)]), MT_F64)
        if g_ml_terminated != 0 { return ml_const_f64_bits(mut m, 0) }
        let dst = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_FFMA, MT_F64, 0, dst, a, b, c, 0)
        return dst
    }

    ml_error(mut m, call_e, str.concat("unsupported __cpu.", mth))
}

fn ml_emit_rt_intrinsic(mut m: MirMod, mth: str, av: Vec[i64]) -> i64 {
    // Hardware-accelerated bit/math/hint ops directly into MIR ops!
    if str.eq(mth, "math_ctz") && av.len() >= 1 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CTZ, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), -1, -1, 0)
        return dst
    }
    if str.eq(mth, "math_clz") && av.len() >= 1 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CLZ, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), -1, -1, 0)
        return dst
    }
    if str.eq(mth, "math_popcnt") && av.len() >= 1 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_POPCNT, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), -1, -1, 0)
        return dst
    }
    if str.eq(mth, "math_rotl") && av.len() >= 2 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ROTL, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), ml_ensure_ty(mut m, av[1], MT_I64), -1, 0)
        return dst
    }
    if str.eq(mth, "math_rotr") && av.len() >= 2 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ROTR, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), ml_ensure_ty(mut m, av[1], MT_I64), -1, 0)
        return dst
    }
    if str.eq(mth, "math_saturating_add") && av.len() >= 2 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SADD_SAT, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), ml_ensure_ty(mut m, av[1], MT_I64), -1, 0)
        return dst
    }
    if str.eq(mth, "math_saturating_sub") && av.len() >= 2 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SSUB_SAT, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), ml_ensure_ty(mut m, av[1], MT_I64), -1, 0)
        return dst
    }
    if (str.eq(mth, "bits_bswap64") || str.eq(mth, "bits_bswap32") || str.eq(mth, "bits_bswap16")) && av.len() >= 1 {
        let sub = if str.eq(mth, "bits_bswap64") { 8 } else if str.eq(mth, "bits_bswap32") { 4 } else { 2 }
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BSWAP, MT_I64, sub, dst, ml_ensure_ty(mut m, av[0], MT_I64), -1, -1, 0)
        return dst
    }
    if (str.eq(mth, "bits_rotl32") || str.eq(mth, "bits_rotr32")) && av.len() == 2 {
        // Replicate the low word into both halves to obtain a 32-bit rotate
        // using the native 64-bit op, independent of the high 32 input bits.
        let mask = ml_const_i64(mut m, 0xffffffff)
        let lo = ml_emit_compound_op(mut m, AOP_BITAND, av[0], mask, 0)
        let hi = ml_emit_compound_op(mut m, AOP_SHL, lo, ml_const_i64(mut m, 32), 0)
        let x = ml_emit_compound_op(mut m, AOP_BITOR, lo, hi, 0)
        let op = if str.eq(mth, "bits_rotl32") { MOP_ROTL } else { MOP_ROTR }
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_I64, 0, dst, x, av[1], -1, 0)
        return ml_emit_compound_op(mut m, AOP_BITAND, dst, mask, 0)
    }
    if str.eq(mth, "bits_lshr") && av.len() >= 2 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LSHR, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), ml_ensure_ty(mut m, av[1], MT_I64), -1, 0)
        return dst
    }
    if str.eq(mth, "bits_udiv") && av.len() >= 2 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_UDIV, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), ml_ensure_ty(mut m, av[1], MT_I64), -1, 0)
        return dst
    }
    if str.eq(mth, "bits_urem") && av.len() >= 2 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_UREM, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), ml_ensure_ty(mut m, av[1], MT_I64), -1, 0)
        return dst
    }
    if str.eq(mth, "bits_mul_u128_hi") && av.len() >= 2 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_MULHI_U, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), ml_ensure_ty(mut m, av[1], MT_I64), -1, 0)
        return dst
    }
    if (str.eq(mth, "bits_add_wrap") || str.eq(mth, "bits_sub_wrap") || str.eq(mth, "bits_mul_wrap")) && av.len() >= 2 {
        let op = if str.eq(mth, "bits_add_wrap") { MOP_ADD } else if str.eq(mth, "bits_sub_wrap") { MOP_SUB } else { MOP_MUL }
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), ml_ensure_ty(mut m, av[1], MT_I64), -1, 0)
        return dst
    }
    if (str.eq(mth, "bits_ult") || str.eq(mth, "bits_ule") || str.eq(mth, "bits_ugt") || str.eq(mth, "bits_uge")) && av.len() >= 2 {
        var cc = CC_ULT
        if str.eq(mth, "bits_ule") { cc = CC_ULE }
        else if str.eq(mth, "bits_ugt") { cc = CC_UGT }
        else if str.eq(mth, "bits_uge") { cc = CC_UGE }
        let dst = mir_new_vreg(mut m, MT_BOOL)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, cc, dst, ml_ensure_ty(mut m, av[0], MT_I64), ml_ensure_ty(mut m, av[1], MT_I64), -1, 0)
        return dst
    }
    if (str.eq(mth, "math_sqrt_f64") || str.eq(mth, "math_fabs_f64") || str.eq(mth, "math_floor_f64") ||
        str.eq(mth, "math_ceil_f64") || str.eq(mth, "math_round_f64")) && av.len() >= 1
    {
        var op = MOP_FSQRT
        if str.eq(mth, "math_fabs_f64") { op = MOP_FABS }
        else if str.eq(mth, "math_floor_f64") { op = MOP_FFLOOR }
        else if str.eq(mth, "math_ceil_f64") { op = MOP_FCEIL }
        else if str.eq(mth, "math_round_f64") { op = MOP_FROUND }
        let dst = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_F64, 0, dst, ml_ensure_ty(mut m, av[0], MT_F64), -1, -1, 0)
        return dst
    }
    if (str.eq(mth, "math_fmin_f64") || str.eq(mth, "math_fmax_f64")) && av.len() >= 2 {
        let op = if str.eq(mth, "math_fmin_f64") { MOP_FMIN } else { MOP_FMAX }
        let dst = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_F64, 0, dst, ml_ensure_ty(mut m, av[0], MT_F64), ml_ensure_ty(mut m, av[1], MT_F64), -1, 0)
        return dst
    }
    if str.eq(mth, "math_fma_f64") && av.len() >= 3 {
        let dst = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_FFMA, MT_F64, 0, dst, ml_ensure_ty(mut m, av[0], MT_F64), ml_ensure_ty(mut m, av[1], MT_F64), ml_ensure_ty(mut m, av[2], MT_F64), 0)
        return dst
    }
    if str.eq(mth, "math_f64_to_bits") && av.len() >= 1 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_BITS, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_F64), -1, -1, 0)
        return dst
    }
    if str.eq(mth, "math_f64_from_bits") && av.len() >= 1 {
        let dst = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BITS_TO_F64, MT_F64, 0, dst, ml_ensure_ty(mut m, av[0], MT_I64), -1, -1, 0)
        return dst
    }
    if str.eq(mth, "math_f32_to_bits") && av.len() >= 1 {
        let dst = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F32_TO_BITS, MT_I64, 0, dst, ml_ensure_ty(mut m, av[0], MT_F32), -1, -1, 0)
        return dst
    }
    if str.eq(mth, "math_f32_from_bits") && av.len() >= 1 {
        let f = mir_new_vreg(mut m, MT_F32)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BITS_TO_F32, MT_F32, 0, f, ml_ensure_ty(mut m, av[0], MT_I64), -1, -1, 0)
        let d = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F32_TO_F64, MT_F64, 0, d, f, -1, -1, 0)
        return d
    }
    if str.eq(mth, "math_f16_to_f32") && av.len() >= 1 {
        let f = mir_new_vreg(mut m, MT_F32)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F16_TO_F32, MT_F32, 0, f, ml_ensure_ty(mut m, av[0], MT_I64), -1, -1, 0)
        let d = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F32_TO_F64, MT_F64, 0, d, f, -1, -1, 0)
        return d
    }
    if (str.eq(mth, "hint_likely") || str.eq(mth, "hint_unlikely")) && av.len() == 1 {
        let cond = ml_to_bool(mut m, av[0])
        let hint = if str.eq(mth, "hint_likely") { MH_LIKELY } else { MH_UNLIKELY }
        let result = mir_new_vreg(mut m, MT_BOOL)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_COPY, MT_BOOL, hint, result, cond, -1, -1, 0)
        return result
    }
    if str.eq(mth, "hint_assume") && av.len() == 1 {
        let cond = ml_to_bool(mut m, av[0])
        let ok = mir_add_bb(mut m, g_ml_fid)
        let fail = mir_add_bb(mut m, g_ml_fid)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BR, MT_VOID, MH_ASSUME, -1, cond, ok, fail, 0)
        g_ml_terminated = 1
        ml_switch_bb(fail)
        ml_emit_trap(mut m, "assumption_failed", "std.hint.assume received false")
        ml_switch_bb(ok)
        return ml_const_i64(mut m, 0)
    }
    if str.eq(mth, "hint_black_box") && av.len() == 1 {
        let input = ml_ensure_ty(mut m, av[0], MT_I64)
        let result = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BLACK_BOX, MT_I64, 0, result, input, -1, -1, 0)
        return result
    }
    if str.eq(mth, "hint_spin_loop") {
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_PAUSE, MT_VOID, 0, -1, -1, -1, -1, 0)
        return ml_const_i64(mut m, 0)
    }
    if (str.eq(mth, "hint_prefetch_read") || str.eq(mth, "hint_prefetch_write") ||
        str.eq(mth, "hint_prefetch_vec_f32") || str.eq(mth, "hint_prefetch_vec_u32") ||
        str.eq(mth, "hint_prefetch_vec_i64")) && av.len() >= 2
    {
        let vp = ml_ensure_ty(mut m, av[0], MT_PTR)
        let dp = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, dp, vp, -1, -1, 0)
        var sc: i64 = 1
        if str.eq(mth, "hint_prefetch_vec_f32") || str.eq(mth, "hint_prefetch_vec_u32") { sc = 4 }
        else if str.eq(mth, "hint_prefetch_vec_i64") { sc = 8 }
        let ep = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, ml_ensure_ty(mut m, av[1], MT_I64), sc, 0)
        let rw = if str.eq(mth, "hint_prefetch_write") { 1 } else { 0 }
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_PREFETCH, MT_VOID, rw, -1, ep, -1, -1, 0)
        return ml_const_i64(mut m, 0)
    }

    // General `__rt.<name>(...)` -> resolves to `grace_<name>` in MirMod (or ext sym)!
    let rtk = rt_return_kind(mth)
    let rty = ml_lk_to_mty(rtk)
    var sym = str.concat("grace_", mth)
    if str.eq(mth, "http_request") { sym = "grace_http_client_request" }
    else if str.eq(mth, "http_url_encode") { sym = "grace_url_encode" }
    else if str.eq(mth, "http_url_decode") { sym = "grace_url_decode" }
    else if str.eq(mth, "net_tcp_connect") { sym = "grace_net_tcp_connect_raw" }
    else if str.eq(mth, "net_unix_connect") { sym = "grace_net_unix_connect_raw" }
    else if str.eq(mth, "net_tcp_listen") { sym = "grace_net_tcp_listen_raw" }
    else if str.eq(mth, "net_tcp_accept") { sym = "grace_net_tcp_accept_raw" }
    else if str.eq(mth, "cli_term_is_tty") { sym = "grace_term_is_tty" }
    else if str.eq(mth, "cli_term_width") { sym = "grace_term_width" }
    else if str.eq(mth, "cli_term_color_enabled") { sym = "grace_term_color_enabled" }
    else if str.eq(mth, "cli_ansi_wrap") { sym = "grace_ansi_wrap" }
    else if str.eq(mth, "cli_ansi_strip") { sym = "grace_ansi_strip" }
    else if str.eq(mth, "regex_is_match") { sym = "grace_re_is_match" }
    else if str.eq(mth, "regex_find") { sym = "grace_re_find" }
    else if str.eq(mth, "regex_replace_all") { sym = "grace_re_replace_all" }
    ml_emit_rt_call(mut m, sym, rty, av)
}

// ===========================================================================
// 10. SIMD Lowering (`MOP_V*`)
// ===========================================================================

fn ml_emit_span_bounds_check(mut m: MirMod, vp: i64, off: i64, need: i64, msg: str) {
    let lv = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
    let need_v = ml_const_i64(mut m, need)
    let span = mir_add_bb(mut m, g_ml_fid)
    let ok_bb = mir_add_bb(mut m, g_ml_fid)
    let oob_bb = mir_add_bb(mut m, g_ml_fid)
    // Compare the start before subtracting, avoiding wrap at both ends.
    ml_emit_br_icmp(mut m, CC_ULE, off, lv, span, oob_bb)
    ml_switch_bb(span)
    let remain = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SUB, MT_I64, 0, remain, lv, off, -1, 0)
    ml_emit_br_icmp(mut m, CC_ULE, need_v, remain, ok_bb, oob_bb)
    ml_switch_bb(oob_bb)
    ml_emit_trap(mut m, "bounds_check", msg)
    ml_switch_bb(ok_bb)
}

fn ml_emit_simd_splat(mut m: MirMod, sk: i64, scalar_v: i64) -> i64 {
    if ml_is_pair(sk) {
        let v = ml_emit_simd_splat(mut m, ml_half_kind(sk), scalar_v)
        return ml_pair(mut m, v, v)
    }
    let vty = ml_lk_to_mty(sk)
    let vsub = ml_lk_to_vsub(sk)
    var sc = scalar_v
    if vsub == VSUB_F32X4 || vsub == VSUB_F32X8 { sc = ml_ensure_ty(mut m, scalar_v, MT_F32) }
    else if vsub == VSUB_F64X2 || vsub == VSUB_F64X4 { sc = ml_ensure_ty(mut m, scalar_v, MT_F64) }
    else { sc = ml_ensure_ty(mut m, scalar_v, MT_I64) }
    let r = mir_new_vreg(mut m, vty)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSPLAT, vty, vsub, r, sc, -1, -1, 0)
    r
}

fn ml_emit_simd_binary(mut m: MirMod, sk: i64, op_name: str, lhs: i64, rhs: i64) -> i64 {
    if ml_is_pair(sk) {
        let half = ml_half_kind(sk)
        let lo = ml_emit_simd_binary(mut m, half, op_name, ml_half(mut m, lhs, 0), ml_half(mut m, rhs, 0))
        let hi = ml_emit_simd_binary(mut m, half, op_name, ml_half(mut m, lhs, 1), ml_half(mut m, rhs, 1))
        return ml_pair(mut m, lo, hi)
    }
    let vty = ml_lk_to_mty(sk)
    let vsub = ml_lk_to_vsub(sk)
    let is_u = lk_is_simd_unsigned(sk)

    if str.eq(op_name, "eq") || str.eq(op_name, "ne") || str.eq(op_name, "lt") ||
        str.eq(op_name, "le") || str.eq(op_name, "gt") || str.eq(op_name, "ge")
    {
        var cc = CC_EQ
        if str.eq(op_name, "ne") { cc = CC_NE }
        else if str.eq(op_name, "lt") { cc = if is_u { CC_ULT } else { CC_SLT } }
        else if str.eq(op_name, "le") { cc = if is_u { CC_ULE } else { CC_SLE } }
        else if str.eq(op_name, "gt") { cc = if is_u { CC_UGT } else { CC_SGT } }
        else if str.eq(op_name, "ge") { cc = if is_u { CC_UGE } else { CC_SGE } }
        let r = mir_new_vreg(mut m, vty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VCMP, vty, vsub, r, lhs, rhs, -1, cc)
        return r
    }

    var mop = MOP_VADD
    if str.eq(op_name, "sub") || str.eq(op_name, "sat_sub") { mop = MOP_VSUB }
    else if str.eq(op_name, "mul") { mop = MOP_VMUL }
    else if str.eq(op_name, "div") { mop = MOP_VDIV }
    else if str.eq(op_name, "min") { mop = MOP_VMIN }
    else if str.eq(op_name, "max") { mop = MOP_VMAX }
    else if str.eq(op_name, "and") { mop = MOP_VAND }
    else if str.eq(op_name, "or") { mop = MOP_VOR }
    else if str.eq(op_name, "xor") { mop = MOP_VXOR }
    else if str.eq(op_name, "shl") { mop = MOP_VSHL }
    else if str.eq(op_name, "shr") { mop = MOP_VSHR }
    let r = mir_new_vreg(mut m, vty)
    let mode = if str.starts_with(op_name, "sat_") || (mop == MOP_VSHR && !is_u) { 1 } else { 0 }
    let _ = mir_emit(mut m, g_ml_cur_bb, mop, vty, vsub, r, lhs, rhs, -1, mode)
    r
}

fn ml_emit_simd_unary_not(mut m: MirMod, sk: i64, val: i64) -> i64 {
    let vty = ml_lk_to_mty(sk)
    let vsub = ml_lk_to_vsub(sk)
    let ones = ml_emit_simd_splat(mut m, sk, ml_const_i64(mut m, -1))
    if ml_is_pair(sk) { return ml_emit_simd_binary(mut m, sk, "xor", val, ones) }
    let r = mir_new_vreg(mut m, vty)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VXOR, vty, vsub, r, val, ones, -1, 0)
    r
}

fn ml_emit_simd_static(mut m: MirMod, sk: i64, mth: str, call_e: i64) -> i64 {
    let nargs = ast_clen(call_e)
    let vty = ml_lk_to_mty(sk)
    let vsub = ml_lk_to_vsub(sk)
    if str.eq(mth, "zero") {
        return ml_zero_val(mut m, vty, vsub)
    }
    if str.eq(mth, "splat") && nargs >= 1 {
        let sv = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, vty, vsub) }
        return ml_emit_simd_splat(mut m, sk, sv)
    }
    if (str.eq(mth, "load") || str.eq(mth, "load_vec") || str.eq(mth, "load_str")) && nargs >= 2 {
        let bv = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_PTR)
        if g_ml_terminated != 0 { return ml_zero_val(mut m, vty, vsub) }
        let ov = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)]), MT_I64)
        if g_ml_terminated != 0 { return ml_zero_val(mut m, vty, vsub) }
        if str.eq(mth, "load_str") {
            let ep = mir_new_vreg(mut m, MT_PTR)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, bv, ov, 1, 0)
            let r = mir_new_vreg(mut m, vty)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VLOAD, vty, vsub, r, ep, -1, -1, 0)
            return r
        }
        let from_vec = str.eq(mth, "load_vec")
        let need = if from_vec { lk_simd_lanes(sk) } else { lk_simd_byte_width(sk) }
        if g_proved_bounds.contains(ast_span_key(call_e)) {
            g_ml_elided_bounds += 1
        } else {
            ml_emit_span_bounds_check(mut m, bv, ov, need, "SIMD load out of bounds")
        }
        let dp = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, dp, bv, -1, -1, 0)
        let sc = if from_vec { lk_simd_elem_bytes(sk) } else { 1 }
        let ep = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, ov, sc, 0)
        let r = mir_new_vreg(mut m, vty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VLOAD, vty, vsub, r, ep, -1, -1, 0)
        return r
    }
    if (str.eq(mth, "load_i8") || str.eq(mth, "load_u8") || str.eq(mth, "load_i16") || str.eq(mth, "load_u16")) && nargs >= 2 {
        let bv = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_PTR)
        if g_ml_terminated != 0 { return ml_zero_val(mut m, vty, vsub) }
        let ov = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)]), MT_I64)
        if g_ml_terminated != 0 { return ml_zero_val(mut m, vty, vsub) }
        let eb = if str.eq(mth, "load_i16") || str.eq(mth, "load_u16") { 2 } else { 1 }
        let need = lk_simd_lanes(sk) * eb
        if g_proved_bounds.contains(ast_span_key(call_e)) {
            g_ml_elided_bounds += 1
        } else {
            ml_emit_span_bounds_check(mut m, bv, ov, need, "SIMD widening load out of bounds")
        }
        let dp = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, dp, bv, -1, -1, 0)
        let ep = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, ov, 1, 0)
        let raw = mir_new_vreg(mut m, if need <= 8 { MT_I64 } else { MT_V128 })
        if need <= 8 {
            let width = if need == 4 { MW_U32 } else { MW_I64 }
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, width, raw, ep, -1, -1, 0)
        } else {
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VLOAD, MT_V128, VSUB_U8X16, raw, ep, -1, -1, 0)
        }
        let is_s = if str.eq(mth, "load_i8") || str.eq(mth, "load_i16") { 1 } else { 0 }
        let r = mir_new_vreg(mut m, vty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VWIDEN, vty, vsub, r, raw, -1, -1, is_s | ((eb - 1) << 1))
        return r
    }
    if str.eq(mth, "pack_i32x8") && nargs >= 4 {
        let v0 = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)])
        let v1 = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 1)])
        let v2 = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 2)])
        let v3 = ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 3)])
        if g_ml_terminated != 0 { return ml_zero_val(mut m, vty, vsub) }
        let p01 = mir_new_vreg(mut m, MT_V256)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VPACK, MT_V256, VSUB_I32X8, p01, v0, v1, -1, 0)
        let p23 = mir_new_vreg(mut m, MT_V256)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VPACK, MT_V256, VSUB_I32X8, p23, v2, v3, -1, 0)
        let r = mir_new_vreg(mut m, MT_V256)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VPACK, MT_V256, VSUB_U8X32, r, p01, p23, -1, 0)
        return r
    }
    ml_error(mut m, call_e, str.concat("unsupported static SIMD ", mth))
}

fn ml_emit_simd_instance(mut m: MirMod, rk: i64, rv: i64, mth: str, av: Vec[i64], ak: Vec[i64], call_e: i64) -> i64 {
    let vty = ml_lk_to_mty(rk)
    let vsub = ml_lk_to_vsub(rk)

    if lk_is_simd_mask(rk) {
        if str.eq(mth, "and") || str.eq(mth, "or") || str.eq(mth, "xor") {
            return ml_emit_simd_binary(mut m, rk, mth, rv, av[0])
        }
        if str.eq(mth, "not") { return ml_emit_simd_unary_not(mut m, rk, rv) }
        if str.eq(mth, "bitmask") || str.eq(mth, "movemask") {
            let r = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VMOVEMASK, MT_I64, vsub, r, rv, -1, -1, 0)
            return r
        }
        if str.eq(mth, "any") || str.eq(mth, "none") {
            let bm = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VMOVEMASK, MT_I64, vsub, bm, rv, -1, -1, 0)
            let z = ml_const_i64(mut m, 0)
            let cc = if str.eq(mth, "any") { CC_NE } else { CC_EQ }
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, cc, r, bm, z, -1, 0)
            return r
        }
        if str.eq(mth, "all") {
            let bm = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VMOVEMASK, MT_I64, vsub, bm, rv, -1, -1, 0)
            let lanes = lk_simd_lanes(rk)
            let full_mask = ml_const_i64(mut m, (1 << lanes) - 1)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, bm, full_mask, -1, 0)
            return r
        }
        if str.eq(mth, "count_ones") {
            let bm = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VMOVEMASK, MT_I64, vsub, bm, rv, -1, -1, 0)
            let r = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_POPCNT, MT_I64, 0, r, bm, -1, -1, 0)
            return r
        }
        if str.eq(mth, "first_set") {
            let bm = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VMOVEMASK, MT_I64, vsub, bm, rv, -1, -1, 0)
            let z = ml_const_i64(mut m, 0)
            let isz = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, isz, bm, z, -1, 0)
            let tz = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CTZ, MT_I64, 0, tz, bm, -1, -1, 0)
            let neg1 = ml_const_i64(mut m, -1)
            let r = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SELECT, MT_I64, 0, r, isz, neg1, tz, 0)
            return r
        }
        if str.eq(mth, "select") && av.len() >= 2 {
            let rty = ml_lk_to_mty(ak[0])
            let rsub = ml_lk_to_vsub(ak[0])
            let r = mir_new_vreg(mut m, rty)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VBLEND, rty, rsub, r, rv, av[0], av[1], 0)
            return r
        }
        return ml_error(mut m, call_e, str.concat("unsupported SIMD mask method ", mth))
    }

    // SIMD vector instance methods
    if str.eq(mth, "eq") || str.eq(mth, "ne") || str.eq(mth, "lt") ||
        str.eq(mth, "le") || str.eq(mth, "gt") || str.eq(mth, "ge") ||
        str.eq(mth, "add") || str.eq(mth, "sub") || str.eq(mth, "mul") || str.eq(mth, "div") ||
        str.eq(mth, "and") || str.eq(mth, "or") || str.eq(mth, "xor") ||
        str.eq(mth, "min") || str.eq(mth, "max") || str.eq(mth, "sat_add") || str.eq(mth, "sat_sub") ||
        str.eq(mth, "shl") || str.eq(mth, "shr")
    {
        var rhs = av[0]
        if ak.len() > 0 && !lk_is_simd(ak[0]) { rhs = ml_emit_simd_splat(mut m, rk, rhs) }
        return ml_emit_simd_binary(mut m, rk, mth, rv, rhs)
    }
    if str.eq(mth, "not") { return ml_emit_simd_unary_not(mut m, rk, rv) }
    if str.eq(mth, "fma") && av.len() >= 2 {
        var b = av[0]
        var c = av[1]
        if ak.len() > 0 && !lk_is_simd(ak[0]) { b = ml_emit_simd_splat(mut m, rk, b) }
        if ak.len() > 1 && !lk_is_simd(ak[1]) { c = ml_emit_simd_splat(mut m, rk, c) }
        let r = mir_new_vreg(mut m, vty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VFMA, vty, vsub, r, rv, b, c, 0)
        return r
    }
    if str.eq(mth, "sqrt") || str.eq(mth, "abs") {
        let op = if str.eq(mth, "sqrt") { MOP_VSQRT } else { MOP_VABS }
        let r = mir_new_vreg(mut m, vty)
        let _ = mir_emit(mut m, g_ml_cur_bb, op, vty, vsub, r, rv, -1, -1, 0)
        return r
    }
    if str.eq(mth, "movemask") || str.eq(mth, "bitmask") {
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VMOVEMASK, MT_I64, vsub, r, rv, -1, -1, 0)
        return r
    }
    if str.eq(mth, "select") && av.len() >= 2 {
        let r = mir_new_vreg(mut m, vty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VBLEND, vty, vsub, r, av[0], rv, av[1], 0)
        return r
    }
    if str.eq(mth, "shuffle") && av.len() >= 1 {
        var mask_imm: i64 = 0
        var b: i64 = -1
        if av.len() >= 2 {
            b = av[0]
            mask_imm = ml_eval_const_i64(g_n_i0[ast_child(call_e, 1)])
        } else if ak.len() > 0 && lk_is_simd_vec(ak[0]) {
            b = av[0]
        } else {
            mask_imm = ml_eval_const_i64(g_n_i0[ast_child(call_e, 0)])
        }
        let r = mir_new_vreg(mut m, vty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSHUF, vty, vsub, r, rv, b, -1, mask_imm)
        return r
    }
    if str.eq(mth, "as_i32x4") || str.eq(mth, "as_u8x16") || str.eq(mth, "as_i32x8") || str.eq(mth, "as_u8x32") {
        return rv
    }
    if str.eq(mth, "to_i32x8") || str.eq(mth, "to_f32x8") || str.eq(mth, "to_i32x4") || str.eq(mth, "to_f32x4") {
        let target = ml_lk_to_vsub(simd_method_ret_kind(rk, mth, LK_SCALAR))
        let r = mir_new_vreg(mut m, vty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VWIDEN, vty, target, r, rv, -1, -1, 4)
        return r
    }
    if str.eq(mth, "concat") && rk == LK_F32X8 && av.len() == 1 { return ml_pair(mut m, rv, av[0]) }
    if str.eq(mth, "concat") && rk == LK_U8X16 && av.len() == 1 {
        let r = mir_new_vreg(mut m, MT_V256)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VPACK, MT_V256, VSUB_U8X16, r, rv, av[0], -1, 0)
        return r
    }
    if str.eq(mth, "sum_i8") && rk == LK_U8X32 {
        let ones = ml_emit_simd_splat(mut m, rk, ml_const_i64(mut m, 1))
        let partial = mir_new_vreg(mut m, MT_V256)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VMADDWD, MT_V256, VSUB_I32X8, partial, rv, ones, -1, 0)
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VREDUCE, MT_I64, VSUB_I32X8, r, partial, -1, -1, 0)
        return r
    }
    if (str.eq(mth, "dot_i8") || str.eq(mth, "dot_u8_i8")) && av.len() >= 1 {
        let p = mir_new_vreg(mut m, MT_V256)
        let op1 = if str.eq(mth, "dot_u8_i8") { MOP_VMADDUBSW } else { MOP_VMADDWD }
        let _ = mir_emit(mut m, g_ml_cur_bb, op1, MT_V256, VSUB_I32X8, p, rv, av[0], -1, 0)
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VREDUCE, MT_I64, VSUB_I32X8, r, p, -1, -1, 0)
        return r
    }
    if (str.eq(mth, "dot_i8_vec16") || str.eq(mth, "dot_u8_i8_vec16")) && av.len() == 1 {
        let lhs = ml_alloc_slot(mut m, 32, 32)
        let rhs = ml_alloc_slot(mut m, 32, 32)
        ml_store_slot(mut m, lhs, MT_V256, VSUB_U8X32, rv)
        ml_store_slot(mut m, rhs, MT_V256, VSUB_U8X32, av[0])
        let dst = ml_alloc_slot(mut m, 64, 32)
        let op = if str.eq(mth, "dot_i8_vec16") { MOP_VMADDWD } else { MOP_VMADDUBSW }
        var part = 0
        while part < 2 {
            let a = mir_new_vreg(mut m, MT_V128)
            let b = mir_new_vreg(mut m, MT_V128)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VLOAD, MT_V128, VSUB_U8X16, a, lhs, -1, -1, 16 * part)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VLOAD, MT_V128, VSUB_U8X16, b, rhs, -1, -1, 16 * part)
            let value = mir_new_vreg(mut m, MT_V256)
            let _ = mir_emit(mut m, g_ml_cur_bb, op, MT_V256, VSUB_I32X8, value, a, b, -1, 0)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSTORE, MT_VOID, VSUB_I32X8, -1, dst, value, -1, 32 * part)
            part += 1
        }
        return dst
    }
    if (str.eq(mth, "dot_i8_vec") || str.eq(mth, "dot_u8_i8_vec")) && av.len() >= 1 {
        let p = mir_new_vreg(mut m, MT_V256)
        let op1 = if str.eq(mth, "dot_u8_i8_vec") { MOP_VMADDUBSW } else { MOP_VMADDWD }
        let _ = mir_emit(mut m, g_ml_cur_bb, op1, MT_V256, VSUB_I32X8, p, rv, av[0], -1, 0)
        return p
    }
    if str.eq(mth, "reduce_add") || str.eq(mth, "reduce_min") || str.eq(mth, "reduce_max") {
        let rop = if str.eq(mth, "reduce_min") { 1 } else if str.eq(mth, "reduce_max") { 2 } else { 0 }
        let rty = if lk_is_simd_float(rk) { MT_F64 } else { MT_I64 }
        let r = mir_new_vreg(mut m, rty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VREDUCE, rty, vsub, r, rv, -1, -1, rop)
        return r
    }
    if (str.eq(mth, "lane") || str.eq(mth, "with_lane")) && av.len() >= 1 {
        let index = g_n_i0[ast_child(call_e, 0)]
        let lanes = lk_simd_lanes(rk)
        if ml_is_const_int_expr(index) {
            let idx = ml_eval_const_i64(index)
            if idx < 0 || idx >= lanes { return ml_error(mut m, call_e, "SIMD lane index out of bounds") }
        } else {
            // x86 extract/insert takes an immediate lane. Variable indices
            // instead address exactly one checked scalar in a vector spill.
            let ok = mir_add_bb(mut m, g_ml_fid)
            let bad = mir_add_bb(mut m, g_ml_fid)
            ml_emit_br_icmp(mut m, CC_ULT, av[0], ml_const_i64(mut m, lanes), ok, bad)
            ml_switch_bb(bad)
            ml_emit_trap(mut m, "index_oob", "SIMD lane index out of bounds")
            ml_switch_bb(ok)
            let slot = ml_alloc_typed_slot(mut m, vty)
            ml_store_slot(mut m, slot, vty, vsub, rv)
            let width = lk_simd_elem_bytes(rk)
            let ptr = mir_new_vreg(mut m, MT_PTR)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ptr, slot, av[0], width, 0)
            var tag = if width == 1 { FT_U8 } else if width == 4 { FT_I32 } else { FT_I64 }
            if lk_is_simd_float(rk) { tag = if width == 4 { FT_F32 } else { FT_F64 } }
            if str.eq(mth, "lane") { return ml_emit_field_load(mut m, ptr, 0, tag, LK_SCALAR) }
            ml_emit_field_store(mut m, ptr, 0, tag, av[1])
            return ml_load_slot(mut m, slot, vty, vsub)
        }
    }
    if str.eq(mth, "lane") && ast_clen(call_e) >= 1 {
        let idx = ml_eval_const_i64(g_n_i0[ast_child(call_e, 0)])
        let rty = if lk_is_simd_float(rk) { MT_F64 } else { MT_I64 }
        let r = mir_new_vreg(mut m, rty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VEXTRACT, rty, vsub, r, rv, -1, -1, idx)
        return r
    }
    if str.eq(mth, "with_lane") && ast_clen(call_e) >= 2 {
        let idx = ml_eval_const_i64(g_n_i0[ast_child(call_e, 0)])
        var lv = av[1]
        if vsub == VSUB_F32X4 || vsub == VSUB_F32X8 { lv = ml_ensure_ty(mut m, lv, MT_F32) }
        else if vsub == VSUB_F64X2 || vsub == VSUB_F64X4 { lv = ml_ensure_ty(mut m, lv, MT_F64) }
        else { lv = ml_ensure_ty(mut m, lv, MT_I64) }
        let r = mir_new_vreg(mut m, vty)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VINSERT, vty, vsub, r, rv, lv, -1, idx)
        return r
    }
    if (str.eq(mth, "store") || str.eq(mth, "store_vec")) && av.len() >= 2 {
        let to_vec = str.eq(mth, "store_vec")
        let bv = ml_ensure_ty(mut m, av[0], MT_PTR)
        let ov = ml_ensure_ty(mut m, av[1], MT_I64)
        let need = if to_vec { lk_simd_lanes(rk) } else { lk_simd_byte_width(rk) }
        if g_proved_bounds.contains(ast_span_key(call_e)) {
            g_ml_elided_bounds += 1
        } else {
            ml_emit_span_bounds_check(mut m, bv, ov, need, "SIMD store out of bounds")
        }
        let dp = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, dp, bv, -1, -1, 0)
        let sc = if to_vec { lk_simd_elem_bytes(rk) } else { 1 }
        let ep = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, ov, sc, 0)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSTORE, MT_VOID, vsub, -1, ep, rv, -1, 0)
        return ml_const_i64(mut m, 0)
    }
    ml_error(mut m, call_e, str.concat("unsupported SIMD ", mth))
}

// ===========================================================================
// 11. Inline Vec / Flat Vec[T] / Bytes Fast Paths & Stdlib Dispatch
// ===========================================================================

fn ml_emit_index_addr(mut m: MirMod, id: i64, base: i64, index: i64) -> i64 {
    let bk = ml_infer_expr_kind(base)
    let is_byte = if lk_is_bytes(bk) { 1 } else { 0 }
    let bv = ml_emit_expr(mut m, base)
    if g_ml_terminated != 0 { return -1 }
    let iv = ml_ensure_ty(mut m, ml_emit_expr(mut m, index), MT_I64)
    if g_ml_terminated != 0 { return -1 }
    g_ml_idx_is_byte = is_byte
    let vp = ml_ensure_ty(mut m, bv, MT_PTR)

    if g_proved_bounds.contains(ast_span_key(id)) {
        g_ml_elided_bounds += 1
    } else {
        let lv = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
        let ok_bb = mir_add_bb(mut m, g_ml_fid)
        let oob_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_ULT, iv, lv, ok_bb, oob_bb)
        ml_switch_bb(oob_bb)
        ml_emit_trap(mut m, "index_oob", "index out of bounds")
        ml_switch_bb(ok_bb)
    }

    let dp = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, dp, vp, -1, -1, 0)
    let sc = if is_byte != 0 { 1 } else { 8 }
    let ep = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, iv, sc, 0)
    ep
}

fn ml_emit_flat_vec_elem_ptr(mut m: MirMod, id: i64, base: i64, index: i64, elem_sz: i64) -> i64 {
    let bv = ml_emit_expr(mut m, base)
    if g_ml_terminated != 0 { return -1 }
    let iv = ml_ensure_ty(mut m, ml_emit_expr(mut m, index), MT_I64)
    if g_ml_terminated != 0 { return -1 }
    let vp = ml_ensure_ty(mut m, bv, MT_PTR)

    if g_proved_bounds.contains(ast_span_key(id)) {
        g_ml_elided_bounds += 1
    } else {
        let lv = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
        let ok_bb = mir_add_bb(mut m, g_ml_fid)
        let oob_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_ULT, iv, lv, ok_bb, oob_bb)
        ml_switch_bb(oob_bb)
        ml_emit_trap(mut m, "index_oob", "index out of bounds")
        ml_switch_bb(ok_bb)
    }

    let dp = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, dp, vp, -1, -1, 0)
    if elem_sz == 1 || elem_sz == 2 || elem_sz == 4 || elem_sz == 8 {
        let ep = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, iv, elem_sz, 0)
        return ep
    }
    let off = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_MUL, MT_I64, 0, off, iv, ml_const_i64(mut m, elem_sz), -1, 0)
    let ep = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, off, 1, 0)
    ep
}

fn ml_emit_flat_vec_alloc_slot(mut m: MirMod, vp: i64, elem_sz: i64, out_len_slot: i64) -> i64 {
    let lv = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
    let cv = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, cv, vp, -1, -1, 16)
    let grow_bb = mir_add_bb(mut m, g_ml_fid)
    let ready_bb = mir_add_bb(mut m, g_ml_fid)
    ml_emit_br_icmp(mut m, CC_EQ, lv, cv, grow_bb, ready_bb)

    ml_switch_bb(grow_bb)
    var gargs = Vec[i64].with_capacity(2)
    gargs.push(vp)
    gargs.push(ml_const_i64(mut m, elem_sz))
    let _ = ml_emit_rt_call(mut m, "grace_buf_grow", MT_VOID, gargs)
    ml_emit_jmp(mut m, ready_bb)

    ml_switch_bb(ready_bb)
    let dp = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, dp, vp, -1, -1, 0)
    var ep: i64 = -1
    if elem_sz == 1 || elem_sz == 2 || elem_sz == 4 || elem_sz == 8 {
        ep = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, lv, elem_sz, 0)
    } else {
        let off = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_MUL, MT_I64, 0, off, lv, ml_const_i64(mut m, elem_sz), -1, 0)
        ep = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, off, 1, 0)
    }
    let nlen = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ADD, MT_I64, 0, nlen, lv, ml_const_i64(mut m, 1), -1, 0)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, vp, nlen, -1, 8)
    if out_len_slot >= 0 {
        ml_store_slot(mut m, out_len_slot, MT_I64, 0, lv)
    }
    ep
}

fn ml_emit_flat_vec_method(mut m: MirMod, rv: i64, ve: str, method: str, call_e: i64) -> i64 {
    let vp = ml_ensure_ty(mut m, rv, MT_PTR)
    let esz = ml_velem_size(ve)
    let nargs = ast_clen(call_e)
    if str.eq(method, "len") {
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, r, vp, -1, -1, 8)
        return r
    }
    if str.eq(method, "cap") {
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, r, vp, -1, -1, 16)
        return r
    }
    if str.eq(method, "is_empty") {
        let lv = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
        let r = mir_new_vreg(mut m, MT_BOOL)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, lv, ml_const_i64(mut m, 0), -1, 0)
        return r
    }
    if str.eq(method, "clear") {
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, vp, ml_const_i64(mut m, 0), -1, 8)
        return ml_const_i64(mut m, 0)
    }
    if str.eq(method, "set_len") && nargs >= 1 {
        let nl = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let cv = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, cv, vp, -1, -1, 16)
        let ok_bb = mir_add_bb(mut m, g_ml_fid)
        let oob_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_ULE, nl, cv, ok_bb, oob_bb)
        ml_switch_bb(oob_bb)
        ml_emit_trap(mut m, "bounds_check", "Vec.set_len exceeds capacity")
        ml_switch_bb(ok_bb)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, vp, nl, -1, 8)
        return ml_const_i64(mut m, 0)
    }
    if str.eq(method, "reserve") && nargs >= 1 {
        let ex = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        var a = Vec[i64].with_capacity(3)
        a.push(vp); a.push(ex); a.push(ml_const_i64(mut m, esz))
        let _ = ml_emit_rt_call(mut m, "grace_buf_reserve", MT_VOID, a)
        return ml_const_i64(mut m, 0)
    }
    if str.eq(method, "resize_zeroed") && nargs >= 1 {
        let nl = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        var a = Vec[i64].with_capacity(3)
        a.push(vp); a.push(nl); a.push(ml_const_i64(mut m, esz))
        let _ = ml_emit_rt_call(mut m, "grace_buf_resize_zeroed", MT_VOID, a)
        return ml_const_i64(mut m, 0)
    }
    if str.eq(method, "push_zeroed") {
        let idx_slot = ml_alloc_slot(mut m, 8, 8)
        let ep = ml_emit_flat_vec_alloc_slot(mut m, vp, esz, idx_slot)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_MEMSET, MT_VOID, 0, -1, ep, ml_const_i64(mut m, 0), ml_const_i64(mut m, esz), 0)
        return ml_load_slot(mut m, idx_slot, MT_I64, 0)
    }
    if str.eq(method, "push") && nargs >= 1 {
        let a0: i64 = g_n_i0[ast_child(call_e, 0)]
        if ml_velem_is_struct(ve) {
            if a0 >= 0 && g_n_kind[a0] == NK_STRUCT_LIT {
                let sname = ml_resolve_struct_lit_name(a0)
                let nf = ast_clen(a0)
                var vals = Vec[i64].with_capacity(nf)
                var offs = Vec[i64].with_capacity(nf)
                var tags = Vec[i64].with_capacity(nf)
                var fi: i64 = 0
                while fi < nf {
                    let f = ast_child(a0, fi)
                    let key = str.concat(sname, str.concat(".", g_n_s0.get(f)))
                    let fidx = g_ml_struct_fidx.get_or(key, fi)
                    offs.push(g_ml_struct_foff.get_or(key, fidx * 8))
                    tags.push(g_ml_struct_ftag.get_or(key, FT_I64))
                    vals.push(ml_emit_expr(mut m, g_n_i0[f]))
                    if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
                    fi += 1
                }
                let ep = ml_emit_flat_vec_alloc_slot(mut m, vp, esz, -1)
                fi = 0
                while fi < nf {
                    ml_emit_field_store(mut m, ep, offs[fi], tags[fi], vals[fi])
                    fi += 1
                }
                return ml_const_i64(mut m, 0)
            }
            let src_p = ml_ensure_ty(mut m, ml_emit_expr(mut m, a0), MT_PTR)
            if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
            let ep = ml_emit_flat_vec_alloc_slot(mut m, vp, esz, -1)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_MEMCPY, MT_VOID, 0, -1, ep, src_p, ml_const_i64(mut m, esz), 0)
            return ml_const_i64(mut m, 0)
        }
        let xv = ml_emit_expr(mut m, a0)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let ep = ml_emit_flat_vec_alloc_slot(mut m, vp, esz, -1)
        ml_emit_field_store(mut m, ep, 0, ml_velem_ftag(ve), xv)
        return ml_const_i64(mut m, 0)
    }
    if str.eq(method, "pop") {
        let elk = ml_velem_elem_lk(ve)
        let emty = if ml_velem_is_struct(ve) { MT_PTR } else { ml_lk_to_mty(elk) }
        let lv = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
        let ok_bb = mir_add_bb(mut m, g_ml_fid)
        let emp_bb = mir_add_bb(mut m, g_ml_fid)
        let end_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_SGT, lv, ml_const_i64(mut m, 0), ok_bb, emp_bb)

        ml_switch_bb(emp_bb)
        let zv = ml_zero_val(mut m, emty, 0)
        ml_emit_jmp(mut m, end_bb)

        ml_switch_bb(ok_bb)
        let nl = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SUB, MT_I64, 0, nl, lv, ml_const_i64(mut m, 1), -1, 0)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, vp, nl, -1, 8)
        let dp = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, dp, vp, -1, -1, 0)
        var ep: i64 = -1
        if esz == 1 || esz == 2 || esz == 4 || esz == 8 {
            ep = mir_new_vreg(mut m, MT_PTR)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, nl, esz, 0)
        } else {
            let off = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_MUL, MT_I64, 0, off, nl, ml_const_i64(mut m, esz), -1, 0)
            ep = mir_new_vreg(mut m, MT_PTR)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, off, 1, 0)
        }
        var pv = ep
        if !ml_velem_is_struct(ve) {
            pv = ml_emit_field_load(mut m, ep, 0, ml_velem_ftag(ve), elk)
        }
        pv = ml_ensure_ty(mut m, pv, emty)
        ml_emit_jmp(mut m, end_bb)

        ml_switch_bb(end_bb)
        var pbbs = Vec[i64].with_capacity(2)
        pbbs.push(emp_bb); pbbs.push(ok_bb)
        var pvals = Vec[i64].with_capacity(2)
        pvals.push(zv); pvals.push(pv)
        let res = mir_new_vreg(mut m, emty)
        let _ = mir_emit_phi(mut m, g_ml_cur_bb, emty, res, pbbs, pvals)
        return res
    }
    ml_error(mut m, call_e, str.concat("unsupported vector ", method))
}

fn ml_emit_bytes_wide_load(mut m: MirMod, rv: i64, off0: i64, width: i64, big_endian: bool, signed_ext: bool, is_float: bool, proved: bool) -> i64 {
    let vp = ml_ensure_ty(mut m, rv, MT_PTR)
    let off = ml_ensure_ty(mut m, off0, MT_I64)
    if !proved {
        ml_emit_span_bounds_check(mut m, vp, off, width, "Bytes read out of bounds")
    }
    let dp = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, dp, vp, -1, -1, 0)
    let ep = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, off, 1, 0)
    if is_float {
        if width == 4 {
            let f = mir_new_vreg(mut m, MT_F32)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_F32, MW_F32, f, ep, -1, -1, 0)
            let d = mir_new_vreg(mut m, MT_F64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F32_TO_F64, MT_F64, 0, d, f, -1, -1, 0)
            return d
        }
        let d = mir_new_vreg(mut m, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_F64, MW_F64, d, ep, -1, -1, 0)
        return d
    }
    var mw = MW_I64
    if width == 2 { mw = if signed_ext { MW_I16 } else { MW_U16 } }
    else if width == 4 { mw = if signed_ext && !big_endian { MW_I32 } else { MW_U32 } }
    let raw = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, mw, raw, ep, -1, -1, 0)
    if big_endian {
        let sw = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BSWAP, MT_I64, width, sw, raw, -1, -1, 0)
        return sw
    }
    raw
}

fn ml_emit_bytes_wide_store(mut m: MirMod, rv: i64, off0: i64, val0: i64, width: i64, big_endian: bool, is_float: bool, proved: bool) -> i64 {
    let vp = ml_ensure_ty(mut m, rv, MT_PTR)
    let off = ml_ensure_ty(mut m, off0, MT_I64)
    if !proved {
        ml_emit_span_bounds_check(mut m, vp, off, width, "Bytes write out of bounds")
    }
    let dp = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, dp, vp, -1, -1, 0)
    let ep = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, ep, dp, off, 1, 0)
    if is_float {
        if width == 4 {
            let f = ml_ensure_ty(mut m, val0, MT_F32)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_F32, -1, ep, f, -1, 0)
            return ml_const_i64(mut m, 0)
        }
        let d = ml_ensure_ty(mut m, val0, MT_F64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_F64, -1, ep, d, -1, 0)
        return ml_const_i64(mut m, 0)
    }
    var val = ml_ensure_ty(mut m, val0, MT_I64)
    if big_endian {
        let sw = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_BSWAP, MT_I64, width, sw, val, -1, -1, 0)
        val = sw
    }
    var mw = MW_I64
    if width == 2 { mw = MW_U16 }
    else if width == 4 { mw = MW_U32 }
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, mw, -1, ep, val, -1, 0)
    ml_const_i64(mut m, 0)
}

fn ml_try_stack_unbox(mut m: MirMod, var_name: str, init_e: i64, decl_velem: str) -> i64 {
    g_ml_su_velem = ""
    if g_ml_ret_vars.contains(var_name) || init_e < 0 || g_n_kind[init_e] != NK_METHOD_CALL { return -1 }
    let r: i64 = g_n_i0[init_e]
    let mth = g_n_s0.get(init_e)

    var ve = ml_velem_from_ctor_recv(r)
    var is_vec_ctor = str.len(ve) > 0
    if !is_vec_ctor && r >= 0 && g_n_kind[r] == NK_INDEX {
        let b: i64 = g_n_i0[r]
        if b >= 0 && g_n_kind[b] == NK_PATH && str.eq(g_n_s0.get(b), "Vec") { is_vec_ctor = true }
    }
    if !is_vec_ctor && r >= 0 && g_n_kind[r] == NK_PATH && str.eq(g_n_s0.get(r), "Vec") {
        is_vec_ctor = true
        if str.len(decl_velem) > 0 { ve = decl_velem }
    }
    if is_vec_ctor && (str.eq(mth, "new") || str.eq(mth, "with_capacity") || str.eq(mth, "zeroed")) {
        let hdr = ml_alloc_slot(mut m, 24, 8)
        if str.len(ve) > 0 {
            let esz = ml_velem_size(ve)
            if str.eq(mth, "new") {
                var a = Vec[i64].with_capacity(1); a.push(hdr)
                let _ = ml_emit_rt_call(mut m, "grace_bytes_init", MT_VOID, a)
            } else {
                let nval = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(init_e, 0)]), MT_I64)
                var a = Vec[i64].with_capacity(3); a.push(hdr); a.push(nval); a.push(ml_const_i64(mut m, esz))
                let sym = if str.eq(mth, "with_capacity") { "grace_buf_init_cap" } else { "grace_buf_init_zeroed" }
                let _ = ml_emit_rt_call(mut m, sym, MT_VOID, a)
            }
            let slot = ml_alloc_slot(mut m, 8, 8)
            ml_store_slot(mut m, slot, MT_PTR, 0, hdr)
            g_ml_su_kind = LK_STACK_FLAT_VEC
            g_ml_su_velem = ve
            return slot
        }
        if str.eq(mth, "new") {
            var a = Vec[i64].with_capacity(1); a.push(hdr)
            let _ = ml_emit_rt_call(mut m, "grace_vec_init", MT_VOID, a)
        } else {
            let nval = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(init_e, 0)]), MT_I64)
            var a = Vec[i64].with_capacity(2); a.push(hdr); a.push(nval)
            let sym = if str.eq(mth, "with_capacity") { "grace_vec_init_cap" } else { "grace_vec_init_zeroed" }
            let _ = ml_emit_rt_call(mut m, sym, MT_VOID, a)
        }
        let slot = ml_alloc_slot(mut m, 8, 8)
        ml_store_slot(mut m, slot, MT_PTR, 0, hdr)
        g_ml_su_kind = LK_STACK_VEC
        return slot
    }
    if r >= 0 && g_n_kind[r] == NK_PATH && str.eq(g_n_s0.get(r), "Bytes") &&
        (str.eq(mth, "new") || str.eq(mth, "with_capacity") || str.eq(mth, "zeroed"))
    {
        let hdr = ml_alloc_slot(mut m, 24, 8)
        if str.eq(mth, "new") {
            var a = Vec[i64].with_capacity(1); a.push(hdr)
            let _ = ml_emit_rt_call(mut m, "grace_bytes_init", MT_VOID, a)
        } else {
            let nval = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(init_e, 0)]), MT_I64)
            var a = Vec[i64].with_capacity(2); a.push(hdr); a.push(nval)
            let sym = if str.eq(mth, "with_capacity") { "grace_bytes_init_cap" } else { "grace_bytes_init_zeroed" }
            let _ = ml_emit_rt_call(mut m, sym, MT_VOID, a)
        }
        let slot = ml_alloc_slot(mut m, 8, 8)
        ml_store_slot(mut m, slot, MT_PTR, 0, hdr)
        g_ml_su_kind = LK_STACK_BYTES
        return slot
    }
    -1
}

fn ml_emit_static_stdlib(mut m: MirMod, typ: str, method: str, av: Vec[i64]) -> i64 {
    if str.eq(typ, "__rt") { return ml_emit_rt_intrinsic(mut m, method, av) }
    if str.eq(typ, "Vec") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_vec_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_vec_with_capacity", MT_PTR, av) }
        if str.eq(method, "zeroed") { return ml_emit_rt_call(mut m, "grace_vec_zeroed", MT_PTR, av) }
    } else if str.eq(typ, "Bytes") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_bytes_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_bytes_with_capacity", MT_PTR, av) }
        if str.eq(method, "zeroed") { return ml_emit_rt_call(mut m, "grace_bytes_zeroed", MT_PTR, av) }
        if str.eq(method, "from_str") { return ml_emit_rt_call(mut m, "grace_bytes_from_str", MT_PTR, av) }
    } else if str.eq(typ, "Arena") {
        if str.eq(method, "new") || str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_arena_new", MT_PTR, Vec[i64].new()) }
    } else if str.eq(typ, "HashMap") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_map_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_map_with_capacity", MT_PTR, av) }
    } else if str.eq(typ, "SecureMap") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_smap_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_smap_with_capacity", MT_PTR, av) }
    } else if str.eq(typ, "HashSet") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_set_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_set_with_capacity", MT_PTR, av) }
    } else if str.eq(typ, "StrMap") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_strmap_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_strmap_with_capacity", MT_PTR, av) }
    } else if str.eq(typ, "BitSet") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_bitset_new", MT_PTR, av) }
    } else if str.eq(typ, "Deque") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_deque_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_deque_with_capacity", MT_PTR, av) }
    } else if str.eq(typ, "BinaryHeap") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_heap_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_heap_with_capacity", MT_PTR, av) }
    } else if str.eq(typ, "StringBuilder") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_sb_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_sb_with_capacity", MT_PTR, av) }
    } else if str.eq(typ, "StrVec") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_strvec_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_strvec_with_capacity", MT_PTR, av) }
    } else if str.eq(typ, "Html") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_html_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_html_with_capacity", MT_PTR, av) }
    } else if str.eq(typ, "HttpServer") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_http_new", MT_PTR, av) }
    } else if str.eq(typ, "JsonDoc") {
        if str.eq(method, "parse") { return ml_emit_rt_call(mut m, "grace_json_parse", MT_PTR, av) }
    } else if str.eq(typ, "JsonBuilder") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_jb_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_jb_with_capacity", MT_PTR, av) }
    } else if str.eq(typ, "Dict") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_dict_new", MT_PTR, av) }
        if str.eq(method, "with_capacity") { return ml_emit_rt_call(mut m, "grace_dict_with_capacity", MT_PTR, av) }
    } else if str.eq(typ, "Regex") {
        if str.eq(method, "compile") { return ml_emit_rt_call(mut m, "grace_regex_compile", MT_PTR, av) }
    } else if str.eq(typ, "Cli") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_cli_new", MT_PTR, av) }
    } else if str.eq(typ, "Response") {
        let sym = str.concat("grace_http_resp_", method)
        var args = Vec[i64].with_capacity(2)
        if av.len() == 1 && (str.eq(method, "html") || str.eq(method, "text") || str.eq(method, "json")) {
            args.push(ml_const_i64(mut m, 200)); args.push(av[0])
        } else if av.len() == 1 && str.eq(method, "redirect") {
            args.push(av[0]); args.push(ml_const_i64(mut m, 302))
        } else if av.len() == 0 && str.eq(method, "empty") {
            args.push(ml_const_i64(mut m, 204))
        } else { return ml_emit_rt_call(mut m, sym, MT_PTR, av) }
        return ml_emit_rt_call(mut m, sym, MT_PTR, args)
    } else if str.eq(typ, "Rng") {
        if str.eq(method, "seeded") { return ml_emit_rt_call(mut m, "grace_rng_seeded", MT_PTR, av) }
    } else if str.eq(typ, "AtomicI64") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_atomic_new", MT_PTR, av) }
    } else if str.eq(typ, "Mutex") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_mutex_new", MT_PTR, av) }
    } else if str.eq(typ, "EventLoop") {
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_evloop_new", MT_PTR, av) }
        if str.eq(method, "with_backend") { return ml_emit_rt_call(mut m, "grace_evloop_with_backend", MT_PTR, av) }
    } else if str.eq(typ, "Clock") {
        if str.eq(method, "now") { return ml_emit_rt_call(mut m, "grace_clock_now_ns", MT_I64, Vec[i64].new()) }
    } else if str.eq(typ, "task") {
        if str.eq(method, "sleep") { let _ = ml_emit_rt_call(mut m, "grace_task_sleep_ns", MT_VOID, av); return ml_const_i64(mut m, 0) }
    }
    -1
}

fn ml_emit_instance_stdlib(mut m: MirMod, rk: i64, rv: i64, method: str, av: Vec[i64]) -> i64 {
    let vp = ml_ensure_ty(mut m, rv, MT_PTR)
    var all = Vec[i64].with_capacity(av.len() + 1)
    all.push(vp)
    var i: i64 = 0
    while i < av.len() { all.push(av[i]); i += 1 }

    // Inline fast paths for Vec
    if lk_is_vec(rk) {
        if str.eq(method, "push") && av.len() >= 1 {
            let val = ml_ensure_ty(mut m, av[0], MT_I64)
            let lv = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
            let cv = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, cv, vp, -1, -1, 16)
            let grow_bb = mir_add_bb(mut m, g_ml_fid)
            let fast_bb = mir_add_bb(mut m, g_ml_fid)
            let done_bb = mir_add_bb(mut m, g_ml_fid)
            ml_emit_br_icmp(mut m, CC_EQ, lv, cv, grow_bb, fast_bb)

            ml_switch_bb(grow_bb)
            var gargs = Vec[i64].with_capacity(2)
            gargs.push(vp); gargs.push(val)
            let _ = ml_emit_rt_call(mut m, "grace_vec_grow", MT_VOID, gargs)
            ml_emit_jmp(mut m, done_bb)

            ml_switch_bb(fast_bb)
            let dp = mir_new_vreg(mut m, MT_PTR)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, dp, vp, -1, -1, 0)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE_IDX, MT_VOID, mir_pack_store_idx_sub(MW_I64, 8), -1, dp, lv, val, 0)
            let nlen = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ADD, MT_I64, 0, nlen, lv, ml_const_i64(mut m, 1), -1, 0)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, vp, nlen, -1, 8)
            ml_emit_jmp(mut m, done_bb)

            ml_switch_bb(done_bb)
            return ml_const_i64(mut m, 0)
        }
        if str.eq(method, "len") {
            let r = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, r, vp, -1, -1, 8)
            return r
        }
        if str.eq(method, "cap") {
            let r = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, r, vp, -1, -1, 16)
            return r
        }
        if str.eq(method, "is_empty") {
            let lv = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, lv, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        if str.eq(method, "reserve") && av.len() >= 1 {
            var a = Vec[i64].with_capacity(3)
            a.push(vp); a.push(ml_ensure_ty(mut m, av[0], MT_I64)); a.push(ml_const_i64(mut m, 8))
            let _ = ml_emit_rt_call(mut m, "grace_buf_reserve", MT_VOID, a)
            return ml_const_i64(mut m, 0)
        }
        if str.eq(method, "pop") { return ml_emit_rt_call(mut m, "grace_vec_pop", MT_I64, all) }
        if str.eq(method, "clear") { let _ = ml_emit_rt_call(mut m, "grace_vec_clear", MT_VOID, all); return ml_const_i64(mut m, 0) }
    } else if lk_is_bytes(rk) {
        if (str.eq(method, "push") || str.eq(method, "push_byte")) && av.len() >= 1 {
            let val = ml_ensure_ty(mut m, av[0], MT_I64)
            let lv = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
            let cv = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, cv, vp, -1, -1, 16)
            let grow_bb = mir_add_bb(mut m, g_ml_fid)
            let fast_bb = mir_add_bb(mut m, g_ml_fid)
            let done_bb = mir_add_bb(mut m, g_ml_fid)
            ml_emit_br_icmp(mut m, CC_EQ, lv, cv, grow_bb, fast_bb)

            ml_switch_bb(grow_bb)
            var gargs = Vec[i64].with_capacity(2)
            gargs.push(vp); gargs.push(val)
            let _ = ml_emit_rt_call(mut m, "grace_bytes_grow", MT_VOID, gargs)
            ml_emit_jmp(mut m, done_bb)

            ml_switch_bb(fast_bb)
            let dp = mir_new_vreg(mut m, MT_PTR)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, dp, vp, -1, -1, 0)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE_IDX, MT_VOID, mir_pack_store_idx_sub(MW_U8, 1), -1, dp, lv, val, 0)
            let nlen = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ADD, MT_I64, 0, nlen, lv, ml_const_i64(mut m, 1), -1, 0)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, vp, nlen, -1, 8)
            ml_emit_jmp(mut m, done_bb)

            ml_switch_bb(done_bb)
            return ml_const_i64(mut m, 0)
        }
        if str.eq(method, "len") {
            let r = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, r, vp, -1, -1, 8)
            return r
        }
        if str.eq(method, "cap") {
            let r = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, r, vp, -1, -1, 16)
            return r
        }
        if str.eq(method, "is_empty") {
            let lv = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, lv, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        if str.eq(method, "slice_str") || str.eq(method, "to_str") || str.eq(method, "slice_copy") {
            return ml_emit_rt_call(mut m, str.concat("grace_bytes_", method), MT_PTR, all)
        }
        if str.eq(method, "slice_eq") || str.eq(method, "slice_eq_str") || str.eq(method, "eq") ||
            str.eq(method, "slice_hash") || str.eq(method, "slice_parse_i64") ||
            str.eq(method, "find_byte") || str.eq(method, "count_byte")
        {
            return ml_emit_rt_call(mut m, str.concat("grace_bytes_", method), MT_I64, all)
        }
        let _ = ml_emit_rt_call(mut m, str.concat("grace_bytes_", method), MT_VOID, all)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_HASHMAP {
        if str.eq(method, "insert") || str.eq(method, "clear") {
            let _ = ml_emit_rt_call(mut m, str.concat("grace_map_", method), MT_VOID, all)
            return ml_const_i64(mut m, 0)
        }
        if str.eq(method, "is_empty") {
            let l = ml_emit_rt_call(mut m, "grace_map_len", MT_I64, all)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, l, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        return ml_emit_rt_call(mut m, str.concat("grace_map_", method), MT_I64, all)
    } else if rk == LK_HASHSET {
        if str.eq(method, "clear") { let _ = ml_emit_rt_call(mut m, "grace_set_clear", MT_VOID, all); return ml_const_i64(mut m, 0) }
        return ml_emit_rt_call(mut m, str.concat("grace_set_", method), MT_I64, all)
    } else if rk == LK_STRMAP {
        if str.eq(method, "insert") || str.eq(method, "clear") {
            let _ = ml_emit_rt_call(mut m, str.concat("grace_strmap_", method), MT_VOID, all)
            return ml_const_i64(mut m, 0)
        }
        return ml_emit_rt_call(mut m, str.concat("grace_strmap_", method), MT_I64, all)
    } else if rk == LK_BITSET {
        if str.eq(method, "test") || str.eq(method, "count") || str.eq(method, "next_set") {
            return ml_emit_rt_call(mut m, str.concat("grace_bitset_", method), MT_I64, all)
        }
        let _ = ml_emit_rt_call(mut m, str.concat("grace_bitset_", method), MT_VOID, all)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_DEQUE {
        if str.eq(method, "push_back") || str.eq(method, "push_front") || str.eq(method, "clear") {
            let _ = ml_emit_rt_call(mut m, str.concat("grace_deque_", method), MT_VOID, all)
            return ml_const_i64(mut m, 0)
        }
        return ml_emit_rt_call(mut m, str.concat("grace_deque_", method), MT_I64, all)
    } else if rk == LK_HEAP {
        if str.eq(method, "push") || str.eq(method, "clear") {
            let _ = ml_emit_rt_call(mut m, str.concat("grace_heap_", method), MT_VOID, all)
            return ml_const_i64(mut m, 0)
        }
        return ml_emit_rt_call(mut m, str.concat("grace_heap_", method), MT_I64, all)
    } else if rk == LK_SB {
        if str.eq(method, "finish") { return ml_emit_rt_call(mut m, "grace_sb_finish", MT_PTR, all) }
        if str.eq(method, "len") { return ml_emit_rt_call(mut m, "grace_sb_len", MT_I64, all) }
        if str.eq(method, "capacity") { return ml_emit_rt_call(mut m, "grace_sb_capacity", MT_I64, all) }
        if str.eq(method, "push_f64") && all.len() >= 2 {
            all[1] = ml_ensure_ty(mut m, all[1], MT_I64)
        }
        let _ = ml_emit_rt_call(mut m, str.concat("grace_sb_", method), MT_VOID, all)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_STRVEC {
        if str.eq(method, "get") || str.eq(method, "pop") || str.eq(method, "join") {
            return ml_emit_rt_call(mut m, str.concat("grace_strvec_", method), MT_PTR, all)
        }
        if str.eq(method, "len") { return ml_emit_rt_call(mut m, "grace_strvec_len", MT_I64, all) }
        if str.eq(method, "is_empty") {
            let l = ml_emit_rt_call(mut m, "grace_strvec_len", MT_I64, all)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, l, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        let _ = ml_emit_rt_call(mut m, str.concat("grace_strvec_", method), MT_VOID, all)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_DICT {
        if str.eq(method, "get") || str.eq(method, "get_or") || str.eq(method, "keys") {
            return ml_emit_rt_call(mut m, str.concat("grace_dict_", method), MT_PTR, all)
        }
        if str.eq(method, "set") || str.eq(method, "clear") {
            let _ = ml_emit_rt_call(mut m, str.concat("grace_dict_", method), MT_VOID, all)
            return ml_const_i64(mut m, 0)
        }
        return ml_emit_rt_call(mut m, str.concat("grace_dict_", method), MT_I64, all)
    } else if rk == LK_CLI {
        let is_str = str.eq(method, "get") || str.eq(method, "pos") || str.eq(method, "subcommand") || str.eq(method, "help_text")
        return ml_emit_rt_call(mut m, str.concat("grace_cli_", method), if is_str { MT_PTR } else { MT_I64 }, all)
    } else if rk == LK_HTTP {
        if av.len() == 2 && (str.eq(method, "get") || str.eq(method, "post") || str.eq(method, "put") ||
            str.eq(method, "patch") || str.eq(method, "delete") || str.eq(method, "any")) {
            var route = Vec[i64].with_capacity(4)
            route.push(vp)
            route.push(ml_const_str(mut m, if str.eq(method, "any") { "*" } else { method.to_upper() }))
            route.push(av[0]); route.push(av[1])
            return ml_emit_rt_call(mut m, "grace_http_route", MT_I64, route)
        }
        return ml_emit_rt_call(mut m, str.concat("grace_http_", method), MT_I64, all)
    } else if rk == LK_HTTP_REQ {
        let ty = if str.eq(method, "query_i64") { MT_I64 } else { MT_PTR }
        return ml_emit_rt_call(mut m, str.concat("grace_http_req_", method), ty, all)
    } else if rk == LK_HTTP_RESP {
        let n = if str.eq(method, "status") { "set_status" } else { method }
        return ml_emit_rt_call(mut m, str.concat("grace_http_resp_", n), MT_PTR, all)
    } else if rk == LK_HTTP_CLIENT_RESP {
        let ty = if str.eq(method, "status") || str.eq(method, "ok") { MT_I64 } else { MT_PTR }
        return ml_emit_rt_call(mut m, str.concat("grace_http_cresp_", method), ty, all)
    } else if rk == LK_HTML {
        if str.eq(method, "finish") { return ml_emit_rt_call(mut m, "grace_html_finish", MT_PTR, all) }
        if str.eq(method, "len") { return ml_emit_rt_call(mut m, "grace_html_len", MT_I64, all) }
        let _ = ml_emit_rt_call(mut m, str.concat("grace_html_", method), MT_VOID, all)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_UINODE {
        if str.eq(method, "prop_f64") && av.len() == 2 {
            all[2] = ml_to_f64_numeric(mut m, av[1], LK_SCALAR)
            return ml_emit_rt_call(mut m, "grace_ui_prop_f64", MT_F64, all)
        }
        if str.eq(method, "has_prop") || str.eq(method, "child_count") || str.eq(method, "diff_count") {
            return ml_emit_rt_call(mut m, str.concat("grace_ui_", method), MT_I64, all)
        }
        return ml_emit_rt_call(mut m, str.concat("grace_ui_", method), MT_PTR, all)
    } else if rk == LK_JSON {
        if str.eq(method, "get_str") || str.eq(method, "get_path") || str.eq(method, "at_str") {
            return ml_emit_rt_call(mut m, str.concat("grace_json_", method), MT_PTR, all)
        }
        return ml_emit_rt_call(mut m, str.concat("grace_json_", method), MT_I64, all)
    } else if rk == LK_JSON_BUILDER {
        if str.eq(method, "finish") { return ml_emit_rt_call(mut m, "grace_jb_finish", MT_PTR, all) }
        let _ = ml_emit_rt_call(mut m, str.concat("grace_jb_", method), MT_VOID, all)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_REGEX {
        if str.eq(method, "find") || str.eq(method, "group") || str.eq(method, "find_all") || str.eq(method, "replace_all") {
            return ml_emit_rt_call(mut m, str.concat("grace_regex_", method), MT_PTR, all)
        }
        return ml_emit_rt_call(mut m, str.concat("grace_regex_", method), MT_I64, all)
    } else if rk == LK_ATOMIC {
        if str.eq(method, "store") { let _ = ml_emit_rt_call(mut m, "grace_atomic_store", MT_VOID, all); return ml_const_i64(mut m, 0) }
        return ml_emit_rt_call(mut m, str.concat("grace_atomic_", method), MT_I64, all)
    } else if rk == LK_MUTEX {
        if str.eq(method, "try_lock") { return ml_emit_rt_call(mut m, "grace_mutex_try_lock", MT_BOOL, all) }
        let _ = ml_emit_rt_call(mut m, str.concat("grace_mutex_", method), MT_VOID, all)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_RNG {
        if str.eq(method, "fill_bytes") { let _ = ml_emit_rt_call(mut m, "grace_rng_fill_bytes", MT_VOID, all); return ml_const_i64(mut m, 0) }
        return ml_emit_rt_call(mut m, str.concat("grace_rng_", method), MT_I64, all)
    } else if rk == LK_ARENA {
        if str.eq(method, "alloc") { return ml_emit_rt_call(mut m, "grace_arena_alloc", MT_PTR, all) }
    } else if rk == LK_EVENT_LOOP {
        if str.eq(method, "backend") { return ml_emit_rt_call(mut m, "grace_evloop_backend", MT_PTR, all) }
        if str.eq(method, "wake") { let _ = ml_emit_rt_call(mut m, "grace_evloop_wake", MT_VOID, all); return ml_const_i64(mut m, 0) }
        let sym = if str.eq(method, "mod_fd") { "grace_evloop_mod" } else { str.concat("grace_evloop_", method) }
        return ml_emit_rt_call(mut m, sym, MT_I64, all)
    } else if lk_is_str(rk) {
        if str.eq(method, "parse_i64") || str.eq(method, "parse_i64_or") {
            if av.len() == 0 { all.push(ml_const_i64(mut m, 0)) }
            return ml_emit_rt_call(mut m, "grace_str_parse_i64_or", MT_I64, all)
        }
        if str.eq(method, "parse_f64") || str.eq(method, "parse_f64_or") {
            if av.len() == 0 { all.push(ml_const_i64(mut m, 0)) }
            return ml_emit_rt_call(mut m, "grace_str_parse_f64_or", MT_F64, all)
        }
        if str.eq(method, "len") { return ml_emit_rt_call(mut m, "grace_str_len", MT_I64, all) }
        if str.eq(method, "is_empty") {
            let l = ml_emit_rt_call(mut m, "grace_str_len", MT_I64, all)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, l, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        if str.eq(method, "byte_at") { return ml_emit_rt_call(mut m, "grace_str_byte_at", MT_I64, all) }
        if str.eq(method, "eq") || str.eq(method, "cmp") || str.eq(method, "find") || str.eq(method, "rfind") ||
            str.eq(method, "find_from") || str.eq(method, "starts_with") || str.eq(method, "ends_with") ||
            str.eq(method, "count_byte") || str.eq(method, "is_valid_utf8") || str.eq(method, "parse_i64_or")
        {
            return ml_emit_rt_call(mut m, str.concat("grace_str_", method), MT_I64, all)
        }
        if str.eq(method, "contains") {
            let idx = ml_emit_rt_call(mut m, "grace_str_find", MT_I64, all)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_SGE, r, idx, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        if str.eq(method, "split") || str.eq(method, "lines") {
            return ml_emit_rt_call(mut m, str.concat("grace_str_", method), MT_PTR, all)
        }
        let text_method = str_owned_method(method)
        if text_method != "" { return ml_emit_rt_call(mut m, str.concat("grace_str_", text_method), MT_PTR, all) }
    }
    -1
}

// ===========================================================================
// 12. Enums, Direct/Indirect Calls, Closures, Thunks & References
// ===========================================================================

fn ml_emit_enum_construct(mut m: MirMod, ename: str, vidx: i64, args_node: i64) -> i64 {
    var nargs: i64 = 0
    if args_node >= 0 { nargs = ast_clen(args_node) }
    let is_niche = g_ml_enum_niche.get_or(ename, 0) == 1
    if is_niche {
        if vidx == 0 { return ml_const_i64(mut m, 0) }
        var vals = Vec[i64].with_capacity(nargs)
        var i: i64 = 0
        while i < nargs {
            vals.push(ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(args_node, i)]), MT_I64))
            if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
            i += 1
        }
        let mem = ml_emit_alloc_struct(mut m, nargs * 8)
        i = 0
        while i < nargs {
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, mem, vals[i], -1, i * 8)
            i += 1
        }
        return ml_ensure_ty(mut m, mem, MT_I64)
    }
    if nargs == 0 {
        return ml_const_i64(mut m, (vidx << 1) | 1)
    }
    var vals = Vec[i64].with_capacity(nargs)
    var i: i64 = 0
    while i < nargs {
        vals.push(ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(args_node, i)]), MT_I64))
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        i += 1
    }
    let mem = ml_emit_alloc_struct(mut m, (nargs + 1) * 8)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, mem, ml_const_i64(mut m, vidx), -1, 0)
    i = 0
    while i < nargs {
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, mem, vals[i], -1, (i + 1) * 8)
        i += 1
    }
    ml_ensure_ty(mut m, mem, MT_I64)
}

fn ml_emit_direct_fn_call(mut m: MirMod, ms: str, vals: Vec[i64]) -> i64 {
    g_ml_has_call = 1
    let fid = ml_queue_fn(mut m, ms)
    let nargs = vals.len()
    var coerced = Vec[i64].with_capacity(nargs)
    var i: i64 = 0
    while i < nargs {
        let pty = ml_fn_param_mty_at(ms, i)
        coerced.push(ml_ensure_ty(mut m, vals[i], pty))
        i += 1
    }
    if ml_is_pair(g_ml_fn_ret_kind.get_or(ms, LK_SCALAR)) {
        coerced.push(ml_alloc_slot(mut m, 64, 32))
    }
    let ret_mty = g_ml_fn_ret_mtys.get_or(ms, if fid >= 0 { m.fn_ret_ty[fid] } else { MT_I64 })
    var dst: i64 = -1
    if ret_mty != MT_VOID { dst = mir_new_vreg(mut m, ret_mty) }
    if fid >= 0 {
        let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL, ret_mty, dst, -1, fid, coerced)
    } else {
        let eid = mir_add_ext_sym(mut m, ms)
        let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL_EXT, ret_mty, dst, -1, eid, coerced)
    }

    // Check `grace_err_flag` if callee can throw!
    if g_ml_throwing_fns.contains(ms) {
        let g_ef = ml_error_flag(mut m)
        let ef = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, ef, g_ef, -1, -1, 0)
        let err_bb = mir_add_bb(mut m, g_ml_fid)
        let ok_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_NE, ef, ml_const_i64(mut m, 0), err_bb, ok_bb)

        ml_switch_bb(err_bb)
        let callee = g_ml_defined_fns.get_or(ms, -1)
        let err_type = if callee >= 0 { g_n_i3[callee] } else { -1 }
        ml_emit_throw_val(mut m, if dst >= 0 { dst } else { ml_const_i64(mut m, 1) }, err_type)

        ml_switch_bb(ok_bb)
    }

    if dst < 0 { return ml_const_i64(mut m, 0) }
    if g_ml_want_raw_ref == 0 && g_ml_fn_ret_is_ref.contains(ms) {
        let rp = ml_ensure_ty(mut m, dst, MT_PTR)
        let dv = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, dv, rp, -1, -1, 0)
        return dv
    }
    dst
}

fn ml_emit_indirect_call(mut m: MirMod, fn_v: i64, vals: Vec[i64]) -> i64 {
    g_ml_has_call = 1
    let clp = ml_ensure_ty(mut m, fn_v, MT_PTR)
    let fnp = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, fnp, clp, -1, -1, 0)
    let envp = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_PTR, MW_I64, envp, clp, -1, -1, 8)
    var cargs = Vec[i64].with_capacity(vals.len() + 1)
    cargs.push(envp)
    var i: i64 = 0
    while i < vals.len() {
        cargs.push(ml_ensure_ty(mut m, vals[i], MT_I64))
        i += 1
    }
    let dst = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL_IND, MT_I64, dst, fnp, 0, cargs)
    dst
}

fn ml_emit_fn_ref_closure(mut m: MirMod, ms: str) -> i64 {
    var gid: i64 = g_ml_fn_thunk_gid.get_or(ms, -1)
    var tfid: i64 = g_ml_fn_thunk_fid.get_or(ms, -1)
    if tfid < 0 {
        let np = g_ml_fn_param_count.get_or(ms, 0)
        let tname = str.concat("grace_thunk_", ms)
        tfid = mir_add_fn(mut m, tname, np + 1, MT_I64, 0)
        gid = mir_add_global(mut m, str.concat("gcl_", ms), 16, 0)
        g_ml_fn_thunk_fid.insert(ms, tfid)
        g_ml_fn_thunk_gid.insert(ms, gid)

        // Save current function cursor and emit thunk body
        let s_fid = g_ml_fid
        let s_entry = g_ml_entry_bb
        let s_bb = g_ml_cur_bb
        let s_anc = g_ml_alloca_anchor
        let s_term = g_ml_terminated
        let s_hcall = g_ml_has_call

        g_ml_fid = tfid
        g_ml_entry_bb = mir_add_bb(mut m, tfid)
        g_ml_cur_bb = g_ml_entry_bb
        g_ml_alloca_anchor = -1
        g_ml_terminated = 0
        g_ml_has_call = 1

        let env_v = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ARG, MT_PTR, 0, env_v, -1, -1, -1, 0)
        var cargs = Vec[i64].with_capacity(np)
        var i: i64 = 0
        while i < np {
            let av = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ARG, MT_I64, 0, av, -1, -1, -1, i + 1)
            let pty = ml_fn_param_mty_at(ms, i)
            cargs.push(ml_ensure_ty(mut m, av, pty))
            i += 1
        }
        let target_fid = ml_queue_fn(mut m, ms)
        let ret_mty = g_ml_fn_ret_mtys.get_or(ms, MT_I64)
        var rval: i64 = -1
        if target_fid >= 0 {
            if ret_mty != MT_VOID { rval = mir_new_vreg(mut m, ret_mty) }
            let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL, ret_mty, rval, -1, target_fid, cargs)
        }
        let out = if rval >= 0 { ml_ensure_ty(mut m, rval, MT_I64) } else { ml_const_i64(mut m, 0) }
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_RET, MT_VOID, 0, -1, out, -1, -1, 0)

        g_ml_fid = s_fid
        g_ml_entry_bb = s_entry
        g_ml_cur_bb = s_bb
        g_ml_alloca_anchor = s_anc
        g_ml_terminated = s_term
        g_ml_has_call = s_hcall
    }
    let gp = ml_const_global(mut m, gid)
    let fp = ml_const_fn(mut m, tfid)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, gp, fp, -1, 0)
    gp
}

fn ml_scan_closure_free_vars(id: i64, mut bound: StrMap, mut seen: StrMap, mut cap_idx: Vec[i64]) {
    if id < 0 { return }
    let k: i64 = g_n_kind[id]
    if k == NK_PATH {
        let nm = g_n_s0.get(id)
        if !bound.contains(nm) && !seen.contains(nm) {
            let lidx = ml_loc_find(nm)
            if lidx >= 0 {
                seen.insert(nm, 1)
                cap_idx.push(lidx)
            }
        }
        return
    }
    if k == NK_BLOCK {
        var i: i64 = 0
        while i < ast_clen(id) { ml_scan_closure_free_vars(ast_child(id, i), mut bound, mut seen, mut cap_idx); i += 1 }
        ml_scan_closure_free_vars(g_n_i0[id], mut bound, mut seen, mut cap_idx)
        return
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        ml_scan_closure_free_vars(g_n_i1[id], mut bound, mut seen, mut cap_idx)
        let pat: i64 = g_n_i3[id]
        if pat >= 0 { ml_scan_pat_bound_names(pat, mut bound) }
        else {
            let bn = g_n_s0.get(id)
            if str.len(bn) > 0 { bound.insert(bn, 1) }
        }
        return
    }
    if k == NK_STMT_EXPR || k == NK_STMT_DEFER || k == NK_STMT_ASSERT ||
        k == NK_RETURN || k == NK_THROW || k == NK_BECOME || k == NK_BREAK ||
        k == NK_TRY || k == NK_COMPTIME || k == NK_HANDLE || k == NK_LOOP ||
        k == NK_WITH || k == NK_FIELD_ACCESS || k == NK_CAST || k == NK_IS
    {
        ml_scan_closure_free_vars(g_n_i0[id], mut bound, mut seen, mut cap_idx)
        return
    }
    if k == NK_STMT_CHECK || k == NK_WHILE || k == NK_INDEX || k == NK_RANGE || k == NK_CATCH {
        ml_scan_closure_free_vars(g_n_i0[id], mut bound, mut seen, mut cap_idx)
        ml_scan_closure_free_vars(g_n_i1[id], mut bound, mut seen, mut cap_idx)
        return
    }
    if k == NK_FOR {
        ml_scan_closure_free_vars(g_n_i0[id], mut bound, mut seen, mut cap_idx)
        let vn = g_n_s0.get(id)
        let had = bound.contains(vn)
        if str.len(vn) > 0 { bound.insert(vn, 1) }
        ml_scan_closure_free_vars(g_n_i1[id], mut bound, mut seen, mut cap_idx)
        if !had && str.len(vn) > 0 { let _ = bound.remove(vn) }
        return
    }
    if k == NK_UNARY { ml_scan_closure_free_vars(g_n_i1[id], mut bound, mut seen, mut cap_idx); return }
    if k == NK_BINARY || k == NK_ASSIGN {
        ml_scan_closure_free_vars(g_n_i1[id], mut bound, mut seen, mut cap_idx)
        ml_scan_closure_free_vars(g_n_i2[id], mut bound, mut seen, mut cap_idx)
        return
    }
    if k == NK_IF {
        ml_scan_closure_free_vars(g_n_i0[id], mut bound, mut seen, mut cap_idx)
        ml_scan_closure_free_vars(g_n_i1[id], mut bound, mut seen, mut cap_idx)
        ml_scan_closure_free_vars(g_n_i2[id], mut bound, mut seen, mut cap_idx)
        return
    }
    if k == NK_CALL || k == NK_METHOD_CALL {
        ml_scan_closure_free_vars(g_n_i0[id], mut bound, mut seen, mut cap_idx)
        var i: i64 = 0
        while i < ast_clen(id) { ml_scan_closure_free_vars(g_n_i0[ast_child(id, i)], mut bound, mut seen, mut cap_idx); i += 1 }
        return
    }
    if k == NK_MATCH {
        ml_scan_closure_free_vars(g_n_i0[id], mut bound, mut seen, mut cap_idx)
        var i: i64 = 0
        while i < ast_clen(id) {
            let arm = ast_child(id, i)
            ml_scan_pat_bound_names(g_n_i0[arm], mut bound)
            ml_scan_closure_free_vars(g_n_i1[arm], mut bound, mut seen, mut cap_idx)
            ml_scan_closure_free_vars(g_n_i2[arm], mut bound, mut seen, mut cap_idx)
            i += 1
        }
        return
    }
    if k == NK_CLOSURE {
        var pi: i64 = 0
        while pi < ast_clen(id) { bound.insert(g_n_s0.get(ast_child(id, pi)), 1); pi += 1 }
        ml_scan_closure_free_vars(g_n_i0[id], mut bound, mut seen, mut cap_idx)
        return
    }
    if k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE || k == NK_INTERP_STR || k == NK_VIEW ||
        k == NK_VNODE_ELEM || k == NK_VNODE_IF || k == NK_VNODE_FOR
    {
        if k == NK_VNODE_IF || k == NK_VNODE_FOR { ml_scan_closure_free_vars(g_n_i0[id], mut bound, mut seen, mut cap_idx) }
        if k == NK_VNODE_FOR && str.len(g_n_s0.get(id)) > 0 { bound.insert(g_n_s0.get(id), 1) }
        var i: i64 = 0
        while i < ast_clen(id) {
            let ch = ast_child(id, i)
            if g_n_kind[ch] == NK_ARG { ml_scan_closure_free_vars(g_n_i0[ch], mut bound, mut seen, mut cap_idx) }
            else { ml_scan_closure_free_vars(ch, mut bound, mut seen, mut cap_idx) }
            i += 1
        }
        return
    }
    if k == NK_VATTR || k == NK_VNODE_TEXT || k == NK_VNODE_RAW || k == NK_VNODE_COMP || k == NK_VNODE_CODE || k == NK_VNODE_STMT {
        ml_scan_closure_free_vars(g_n_i0[id], mut bound, mut seen, mut cap_idx)
    }
}

pub fn ml_emit_closure_val(mut m: MirMod, expr: i64, hint_p0: i64, hint_p1: i64, scoped: bool) -> i64 {
    let hid = g_ml_helper_id
    g_ml_helper_id += 1
    let fname = str.concat("grace_closure_", str.from_i64(hid))
    let body = if g_n_kind[expr] == NK_CLOSURE { g_n_i0[expr] } else { expr }
    let nparams = if g_n_kind[expr] == NK_CLOSURE { ast_clen(expr) } else { 0 }

    // 1. Scan free outer variables BEFORE switching function context
    var bound = StrMap.with_capacity(16)
    var seen = StrMap.with_capacity(16)
    var cap_idx = Vec[i64].with_capacity(8)
    var pi: i64 = 0
    while pi < nparams {
        bound.insert(g_n_s0.get(ast_child(expr, pi)), 1)
        pi += 1
    }
    ml_scan_closure_free_vars(body, mut bound, mut seen, mut cap_idx)

    let ncap = cap_idx.len()
    var cap_names = StrVec.with_capacity(ncap)
    var cap_slots = Vec[i64].with_capacity(ncap)
    var cap_kinds = Vec[i64].with_capacity(ncap)
    var cap_mtys = Vec[i64].with_capacity(ncap)
    var cap_vsubs = Vec[i64].with_capacity(ncap)
    var cap_stypes = StrVec.with_capacity(ncap)
    var cap_tkinds = StrVec.with_capacity(ncap)
    var cap_is_ptrs = Vec[i64].with_capacity(ncap)
    var cap_velems = StrVec.with_capacity(ncap)
    var cap_offsets = Vec[i64].with_capacity(ncap)
    var payload_size = 0
    var ci: i64 = 0
    while ci < ncap {
        let li: i64 = cap_idx[ci]
        cap_names.push(g_ml_loc_name.get(li))
        cap_slots.push(g_ml_loc_slot[li])
        cap_kinds.push(g_ml_loc_kind[li])
        let mt = if g_ml_loc_is_ptr[li] != 0 { ml_lk_to_mty(g_ml_loc_kind[li]) } else { g_ml_loc_mty[li] }
        let sub = g_ml_loc_vsub[li]
        cap_mtys.push(mt)
        cap_vsubs.push(sub)
        cap_offsets.push(payload_size)
        cap_velems.push(g_ml_loc_velem.get(li))
        if sub == ML_PAIR { payload_size += 64 }
        else if mt == MT_V256 { payload_size += 32 }
        else if mt == MT_V128 { payload_size += 16 }
        else { payload_size += 8 }
        cap_stypes.push(g_ml_loc_stype.get(li))
        cap_tkinds.push(g_ml_loc_tkinds.get(li))
        cap_is_ptrs.push(g_ml_loc_is_ptr[li])
        ci += 1
    }

    // 2. Declare & emit `grace_closure_N(env: ptr, a0: i64, ...) -> i64`
    let cfid = mir_add_fn(mut m, fname, nparams + 1, MT_I64, 0)

    let s_fid = g_ml_fid
    let s_entry = g_ml_entry_bb
    let s_bb = g_ml_cur_bb
    let s_anc = g_ml_alloca_anchor
    let s_term = g_ml_terminated
    let s_hcall = g_ml_has_call
    let s_throws = g_ml_fn_throws
    let s_rlk = g_ml_fn_ret_lk
    let s_rmty = g_ml_fn_ret_mty
    let s_rref = g_ml_fn_ret_is_ref_cur
    let s_arena = g_ml_arena_depth
    let s_lbase = g_ml_loc_base
    let s_dbase = g_ml_drop_base
    let s_dfbase = g_ml_defer_base
    let s_h0 = g_ml_hint_p0
    let s_h1 = g_ml_hint_p1
    let s_s1 = g_ml_hint_s1
    let lmark = g_ml_loc_kind.len()
    let dmark = g_ml_drop_kind.len()
    let dfmark = g_ml_defer_expr.len()
    let loop_mark = g_ml_loop_cont.len()
    let catch_mark = g_ml_catch_bb.len()

    g_ml_fid = cfid
    g_ml_entry_bb = mir_add_bb(mut m, cfid)
    g_ml_cur_bb = g_ml_entry_bb
    g_ml_alloca_anchor = -1
    g_ml_terminated = 0
    g_ml_has_call = 0
    g_ml_fn_throws = 0
    g_ml_fn_ret_lk = LK_SCALAR
    g_ml_fn_ret_mty = MT_I64
    g_ml_fn_ret_is_ref_cur = 0
    g_ml_arena_depth = 0
    g_ml_loc_base = lmark
    g_ml_drop_base = dmark
    g_ml_defer_base = dfmark
    g_ml_hint_p0 = 0
    g_ml_hint_p1 = 0
    g_ml_hint_s1 = ""

    // Emit MOP_ARG instructions first in entry block
    let env_arg = mir_new_vreg(mut m, MT_PTR)
    g_ml_alloca_anchor = mir_emit(mut m, g_ml_entry_bb, MOP_ARG, MT_PTR, 0, env_arg, -1, -1, -1, 0)
    var param_vregs = Vec[i64].with_capacity(nparams)
    var i: i64 = 0
    while i < nparams {
        let pv = mir_new_vreg(mut m, MT_I64)
        g_ml_alloca_anchor = mir_emit(mut m, g_ml_entry_bb, MOP_ARG, MT_I64, 0, pv, -1, -1, -1, i + 1)
        param_vregs.push(pv)
        i += 1
    }

    // Unpack captured outer locals from `env_arg`
    ci = 0
    while ci < ncap {
        var ck = cap_kinds[ci]
        if ck == LK_OWNED_STR { ck = LK_STR }
        let cmty = cap_mtys[ci]
        let cvsub = cap_vsubs[ci]
        let cslot = ml_value_slot(mut m, cmty, cvsub)
        let src = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, src, env_arg, -1, 1, cap_offsets[ci])
        let value = ml_load_slot(mut m, src, cmty, cvsub)
        ml_store_slot(mut m, cslot, cmty, cvsub, value)
        ml_loc_push_all(cap_names.get(ci), cslot, ck, cmty, cvsub, cap_stypes.get(ci), cap_tkinds.get(ci), cap_velems.get(ci), 0)
        ci += 1
    }

    // Bind closure parameters
    i = 0
    while i < nparams {
        let p = ast_child(expr, i)
        let pname = g_n_s0.get(p)
        let pty: i64 = g_n_i1[p]
        var pkind = ml_infer_type_node_kind(pty)
        if i == 0 && pty < 0 && hint_p0 != 0 { pkind = hint_p0 }
        if i == 1 && pty < 0 && hint_p1 != 0 { pkind = hint_p1 }
        var pstype = ml_resolve_type_struct_in(pty, g_ml_cur_mod)
        if i == 1 && pty < 0 && str.len(s_s1) > 0 { pstype = s_s1 }
        let ptk = ml_encode_tuple_type_kinds(pty)
        let pmty = ml_lk_to_mty(pkind)
        let pvsub = ml_lk_to_vsub(pkind)
        let pslot = ml_value_slot(mut m, pmty, pvsub)
        ml_store_slot(mut m, pslot, pmty, pvsub, ml_ensure_ty(mut m, param_vregs[i], pmty))
        ml_loc_push_all(pname, pslot, pkind, pmty, pvsub, pstype, ptk, "", 0)
        i += 1
    }

    let rv = ml_emit_expr(mut m, body)
    if g_ml_terminated == 0 {
        ml_emit_defers_from(mut m, dfmark, false)
        ml_emit_drops_from(mut m, dmark, "")
        ml_emit_ret_ok(mut m, ml_ensure_ty(mut m, rv, MT_I64))
    }
    if g_ml_has_call == 0 {
        m.fn_flags[cfid] = m.fn_flags[cfid] | MF_LEAF
    }
    ml_finalize_fn_blocks(mut m, cfid)

    // Restore outer function state
    g_ml_fid = s_fid
    g_ml_entry_bb = s_entry
    g_ml_cur_bb = s_bb
    g_ml_alloca_anchor = s_anc
    g_ml_terminated = s_term
    g_ml_has_call = s_hcall
    g_ml_fn_throws = s_throws
    g_ml_fn_ret_lk = s_rlk
    g_ml_fn_ret_mty = s_rmty
    g_ml_fn_ret_is_ref_cur = s_rref
    g_ml_arena_depth = s_arena
    g_ml_loc_base = s_lbase
    g_ml_drop_base = s_dbase
    g_ml_defer_base = s_dfbase
    g_ml_hint_p0 = s_h0
    g_ml_hint_p1 = s_h1
    g_ml_hint_s1 = s_s1
    ml_loc_truncate(lmark)
    ml_drop_truncate(dmark)
    ml_defer_truncate(dfmark)
    while g_ml_loop_cont.len() > loop_mark {
        let _ = g_ml_loop_cont.pop()
        let _ = g_ml_loop_exit.pop()
        let _ = g_ml_loop_rslot.pop()
        let _ = g_ml_loop_rmty.pop()
        let _ = g_ml_loop_broke.pop()
        let _ = g_ml_loop_cont_hit.pop()
        let _ = g_ml_loop_dmark.pop()
        let _ = g_ml_loop_defmark.pop()
    }
    while g_ml_catch_bb.len() > catch_mark {
        let _ = g_ml_catch_bb.pop()
        let _ = g_ml_catch_eslot.pop()
        let _ = g_ml_catch_dmark.pop()
        let _ = g_ml_catch_defmark.pop()
        let _ = g_ml_catch_type.pop()
    }

    // 3. Materialize `{ fn_ptr, env_ptr }` closure struct in the outer function
    let fp = ml_const_fn(mut m, cfid)
    if ncap == 0 {
        let gid = mir_add_global(mut m, str.concat("gcl_c", str.from_i64(hid)), 16, 0)
        let gp = ml_const_global(mut m, gid)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, gp, fp, -1, 0)
        return gp
    }
    let size = 24 + payload_size
    let buf = if scoped { ml_alloc_slot(mut m, size, 8) } else { ml_emit_alloc_struct(mut m, size) }
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, buf, fp, -1, 0)
    let env_p = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, env_p, buf, -1, 1, 24)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, buf, env_p, -1, 8)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, buf, ml_const_i64(mut m, payload_size), -1, 16)
    ci = 0
    while ci < ncap {
        var src = cap_slots[ci]
        if cap_is_ptrs[ci] != 0 { src = ml_load_slot(mut m, src, MT_PTR, 0) }
        let dst = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, dst, env_p, -1, 1, cap_offsets[ci])
        let value = ml_load_slot(mut m, src, cap_mtys[ci], cap_vsubs[ci])
        ml_store_slot(mut m, dst, cap_mtys[ci], cap_vsubs[ci], value)
        ci += 1
    }
    buf
}

fn ml_emit_place_addr(mut m: MirMod, e: i64) -> i64 {
    if e < 0 { return -1 }
    let k: i64 = g_n_kind[e]
    if k == NK_UNARY && g_n_i0[e] == UOP_MUT {
        return ml_emit_place_addr(mut m, g_n_i1[e])
    }
    if k == NK_PATH {
        let nm = g_n_s0.get(e)
        let lidx = ml_loc_find(nm)
        if lidx >= 0 {
            if g_ml_loc_is_ptr[lidx] != 0 {
                return ml_load_slot(mut m, g_ml_loc_slot[lidx], MT_PTR, 0)
            }
            return g_ml_loc_slot[lidx]
        }
        let nid = mod_resolve_local(g_ml_cur_mod, nm)
        if nid >= 0 && g_n_kind[nid] == NK_STATIC {
            let ms = mod_mangle(g_res_mod, g_res_name)
            let gid = ml_static_id(mut m, ms)
            if gid >= 0 { return ml_const_global(mut m, gid) }
        }
        return -1
    }
    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fname = g_n_s0.get(e)
        if base >= 0 && g_n_kind[base] == NK_PATH && ml_loc_find(g_n_s0.get(base)) < 0 {
            let tmod = mod_resolve_alias(g_ml_cur_mod, g_n_s0.get(base))
            if tmod >= 0 {
                let nid = mod_resolve_member(tmod, fname)
                if nid >= 0 && g_n_kind[nid] == NK_STATIC {
                    let gid = ml_static_id(mut m, mod_mangle(tmod, fname))
                    if gid >= 0 { return ml_const_global(mut m, gid) }
                }
            }
        }
        let st = ml_infer_expr_stype(base)
        let bv = ml_emit_expr(mut m, base)
        if g_ml_terminated != 0 { return -1 }
        // A name alone is never enough to select an offset. Two layouts
        // may both contain "width", with completely different positions.
        var foff = g_ml_struct_foff.get_or(str.concat(st, str.concat(".", fname)), -1)
        if foff < 0 {
            let idx = ml_parse_tuple_idx(fname)
            if idx < 0 { return -1 }
            foff = idx * 8
        }
        let bp = ml_ensure_ty(mut m, bv, MT_PTR)
        let gep = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, gep, bp, -1, 1, foff)
        return gep
    }
    if k == NK_INDEX {
        let base_e: i64 = g_n_i0[e]
        let idx_e: i64 = g_n_i1[e]
        let bk = ml_infer_expr_kind(base_e)
        if lk_is_vec(bk) || lk_is_bytes(bk) { return ml_emit_index_addr(mut m, e, base_e, idx_e) }
        if lk_is_flat_vec(bk) {
            return ml_emit_flat_vec_elem_ptr(mut m, e, base_e, idx_e, ml_velem_size(ml_infer_expr_velem(base_e)))
        }
    }
    -1
}

fn ml_emit_ref_expr(mut m: MirMod, e: i64) -> i64 {
    if e < 0 || g_ml_terminated != 0 { return ml_zero_val(mut m, MT_PTR, 0) }
    let k: i64 = g_n_kind[e]
    if k == NK_UNARY && g_n_i0[e] == UOP_MUT { return ml_emit_ref_expr(mut m, g_n_i1[e]) }
    if k == NK_BLOCK { return ml_emit_block(mut m, e, true) }
    if k == NK_IF { return ml_emit_if(mut m, e, true) }
    let addr = ml_emit_place_addr(mut m, e)
    if addr >= 0 { return ml_ensure_ty(mut m, addr, MT_PTR) }
    if k == NK_CALL || k == NK_METHOD_CALL {
        let saved = g_ml_want_raw_ref
        g_ml_want_raw_ref = 1
        let rv = ml_emit_expr(mut m, e)
        g_ml_want_raw_ref = saved
        return ml_ensure_ty(mut m, rv, MT_PTR)
    }
    let rv = ml_emit_expr(mut m, e)
    if g_ml_terminated != 0 { return ml_zero_val(mut m, MT_PTR, 0) }
    let tmp = ml_alloc_slot(mut m, 8, 8)
    ml_store_slot(mut m, tmp, MT_I64, 0, ml_ensure_ty(mut m, rv, MT_I64))
    tmp
}

// These standard APIs finish the call or copy its environment before
// returning. The source closure is therefore a caller-owned stack value.
fn ml_scoped_callback(ms: str) -> bool {
    let f = g_ml_defined_fns.get_or(ms, -1)
    if f < 0 { return false }
    let mid = g_n_mod[f]
    let key = g_mod_key.get(mid)
    if str.eq(key, "std.ui") { return str.eq(ms, mod_mangle(mid, "batch")) }
    if str.eq(key, "std.thread") {
        return str.eq(ms, mod_mangle(mid, "spawn")) ||
            str.eq(ms, mod_mangle(mid, "ThreadPool_submit")) ||
            str.eq(ms, mod_mangle(mid, "ThreadPool_try_submit"))
    }
    str.eq(key, "std.sync_ext") && str.eq(ms, mod_mangle(mid, "Once_call_once"))
}

fn ml_emit_call_arg(mut m: MirMod, ms: str, arg_idx: i64, arg_expr: i64) -> i64 {
    let rmask = g_ml_fn_ref_mask.get_or(ms, 0)
    let saved = g_ml_want_raw_ref
    g_ml_want_raw_ref = 0
    var res: i64 = -1
    if arg_idx < 62 && ((rmask >> arg_idx) & 1) != 0 {
        res = ml_emit_ref_expr(mut m, arg_expr)
    } else if g_n_kind[arg_expr] == NK_CLOSURE && ml_scoped_callback(ms) {
        res = ml_emit_closure_val(mut m, arg_expr, g_ml_hint_p0, g_ml_hint_p1, true)
    } else {
        res = ml_emit_expr(mut m, arg_expr)
    }
    g_ml_want_raw_ref = saved
    res
}

fn ml_param_is_ref_slot(ch: i64) -> bool {
    if g_n_i2[ch] != 0 { return false }
    let pty: i64 = g_n_i1[ch]
    if pty >= 0 && g_n_kind[pty] == NK_TY_REF { return true }
    if g_n_i0[ch] == PM_MUT && pty >= 0 {
        let pk = ml_infer_type_node_kind(pty)
        let pst = ml_resolve_type_struct_in(pty, g_ml_cur_mod)
        if str.len(pst) == 0 && (pk == LK_SCALAR || pk == LK_BOOL || pk == LK_FLOAT || lk_is_str(pk)) {
            if g_n_kind[pty] == NK_TY_PATH && str.eq(g_n_s1.get(pty), "__named") { return false }
            return true
        }
    }
    false
}

fn ml_compute_fn_ref_mask(f: i64) -> i64 {
    var mask: i64 = 0
    var pidx: i64 = 0
    var i: i64 = 0
    while i < ast_clen(f) {
        let ch = ast_child(f, i)
        if g_n_kind[ch] == NK_PARAM {
            if pidx < 62 && ml_param_is_ref_slot(ch) {
                mask = mask | (1 << pidx)
            }
            pidx += 1
        }
        i += 1
    }
    mask
}

// ===========================================================================
// 13. Unified View DSL Lowering (`html { ... }` & `ui { ... }`)
// ===========================================================================

fn ml_emit_html_view(mut m: MirMod, view_node: i64) -> i64 {
    lower_html_view(view_node)
    if hop_is_pure_static() {
        return ml_const_str(mut m, hop_pure_static_str())
    }
    // Snapshot ops so nested `html { ... }` never clobbers `g_hop_*`
    let nops = g_hop_kind.len()
    let cap = hop_estimate_cap()
    var op_k = Vec[i64].with_capacity(nops)
    var op_e = Vec[i64].with_capacity(nops)
    var op_s0 = StrVec.with_capacity(nops)
    var op_s1 = StrVec.with_capacity(nops)
    var i: i64 = 0
    while i < nops {
        op_k.push(g_hop_kind[i])
        op_e.push(g_hop_expr[i])
        op_s0.push(g_hop_s0.get(i))
        op_s1.push(g_hop_s1.get(i))
        i += 1
    }

    var cargs = Vec[i64].with_capacity(1)
    cargs.push(ml_const_i64(mut m, cap))
    let hptr = ml_emit_rt_call(mut m, "grace_html_with_capacity", MT_PTR, cargs)

    var if_else_bbs = Vec[i64].with_capacity(8)
    var if_end_bbs = Vec[i64].with_capacity(8)
    var if_has_else = Vec[i64].with_capacity(8)
    var if_lmarks = Vec[i64].with_capacity(8)
    var if_dmarks = Vec[i64].with_capacity(8)

    var for_hdr_bbs = Vec[i64].with_capacity(8)
    var for_done_bbs = Vec[i64].with_capacity(8)
    var for_slots = Vec[i64].with_capacity(8)
    var for_lmarks = Vec[i64].with_capacity(8)
    var for_dmarks = Vec[i64].with_capacity(8)

    i = 0
    while i < nops {
        let k: i64 = op_k[i]
        let ex: i64 = op_e[i]
        if k == HOP_STATIC {
            let chunk = op_s0.get(i)
            var a = Vec[i64].with_capacity(3)
            a.push(hptr); a.push(ml_const_str(mut m, chunk)); a.push(ml_const_i64(mut m, str.len(chunk)))
            let _ = ml_emit_rt_call(mut m, "grace_html_raw_len", MT_VOID, a)
        } else if k == HOP_DYN_TEXT {
            let ek = ml_infer_expr_kind(ex)
            let owned = g_ml_infer_owned
            let v = ml_emit_expr(mut m, ex)
            var a = Vec[i64].with_capacity(2)
            a.push(hptr)
            if lk_is_str(ek) {
                let vp = ml_ensure_ty(mut m, v, MT_PTR)
                a.push(vp)
                let _ = ml_emit_rt_call(mut m, "grace_html_text", MT_VOID, a)
                if owned != 0 && ek == LK_OWNED_STR { ml_emit_drop_ptr_val(mut m, vp, "grace_str_free", "") }
            } else if ek == LK_FLOAT {
                var fmt = Vec[i64].with_capacity(2)
                fmt.push(v); fmt.push(ml_const_i64(mut m, -1))
                let text = ml_emit_rt_call(mut m, "grace_str_from_f64", MT_PTR, fmt)
                a.push(text)
                let _ = ml_emit_rt_call(mut m, "grace_html_raw", MT_VOID, a)
                ml_emit_drop_ptr_val(mut m, text, "grace_str_free", "")
            } else if ek == LK_BOOL {
                a.push(ml_ensure_ty(mut m, v, MT_I64))
                let _ = ml_emit_rt_call(mut m, "grace_html_bool", MT_VOID, a)
            } else {
                a.push(ml_ensure_ty(mut m, v, MT_I64))
                let _ = ml_emit_rt_call(mut m, "grace_html_i64", MT_VOID, a)
            }
        } else if k == HOP_DYN_ATTR {
            let aname = op_s0.get(i)
            let pfx = op_s1.get(i)
            let ek = ml_infer_expr_kind(ex)
            let owned = g_ml_infer_owned
            let v = ml_emit_expr(mut m, ex)
            if ek == LK_BOOL && str.len(pfx) == 0 {
                let on_bb = mir_add_bb(mut m, g_ml_fid)
                let off_bb = mir_add_bb(mut m, g_ml_fid)
                ml_emit_br(mut m, v, on_bb, off_bb)
                ml_switch_bb(on_bb)
                let sp_an = str.concat(" ", aname)
                var a = Vec[i64].with_capacity(3)
                a.push(hptr); a.push(ml_const_str(mut m, sp_an)); a.push(ml_const_i64(mut m, str.len(sp_an)))
                let _ = ml_emit_rt_call(mut m, "grace_html_raw_len", MT_VOID, a)
                ml_emit_jmp(mut m, off_bb)
                ml_switch_bb(off_bb)
            } else {
                var open_sb = StringBuilder.with_capacity(32)
                open_sb.push_byte(32)
                open_sb.push_str(aname)
                open_sb.push_str("=\"")
                if str.len(pfx) > 0 { html_escape_into(mut open_sb, pfx) }
                let open_s = open_sb.finish()
                var oa = Vec[i64].with_capacity(3)
                oa.push(hptr); oa.push(ml_const_str(mut m, open_s)); oa.push(ml_const_i64(mut m, str.len(open_s)))
                let _ = ml_emit_rt_call(mut m, "grace_html_raw_len", MT_VOID, oa)
                if lk_is_str(ek) {
                    let vp = ml_ensure_ty(mut m, v, MT_PTR)
                    if str.len(pfx) > 0 {
                        let space = mir_add_bb(mut m, g_ml_fid)
                        let ready = mir_add_bb(mut m, g_ml_fid)
                        var check_args = Vec[i64].with_capacity(1)
                        check_args.push(vp)
                        let n = ml_emit_rt_call(mut m, "grace_str_len", MT_I64, check_args)
                        ml_emit_br(mut m, n, space, ready)
                        ml_switch_bb(space)
                        var spa = Vec[i64].with_capacity(3)
                        spa.push(hptr); spa.push(ml_const_str(mut m, " ")); spa.push(ml_const_i64(mut m, 1))
                        let _ = ml_emit_rt_call(mut m, "grace_html_raw_len", MT_VOID, spa)
                        ml_emit_jmp(mut m, ready)
                        ml_switch_bb(ready)
                    }
                    var ta = Vec[i64].with_capacity(2)
                    ta.push(hptr); ta.push(vp)
                    let _ = ml_emit_rt_call(mut m, "grace_html_text", MT_VOID, ta)
                    if owned != 0 && ek == LK_OWNED_STR { ml_emit_drop_ptr_val(mut m, vp, "grace_str_free", "") }
                } else {
                    var ia = Vec[i64].with_capacity(2)
                    ia.push(hptr); ia.push(ml_ensure_ty(mut m, v, MT_I64))
                    let _ = ml_emit_rt_call(mut m, "grace_html_i64", MT_VOID, ia)
                }
                var qa = Vec[i64].with_capacity(3)
                qa.push(hptr); qa.push(ml_const_str(mut m, "\"")); qa.push(ml_const_i64(mut m, 1))
                let _ = ml_emit_rt_call(mut m, "grace_html_raw_len", MT_VOID, qa)
            }
        } else if k == HOP_RAW || k == HOP_CODE_GRACE {
            let ek = ml_infer_expr_kind(ex)
            let owned = g_ml_infer_owned
            let vp = ml_ensure_ty(mut m, ml_emit_expr(mut m, ex), MT_PTR)
            var a = Vec[i64].with_capacity(2)
            a.push(hptr); a.push(vp)
            let sym = if k == HOP_CODE_GRACE { "grace_html_code_grace" } else { "grace_html_raw" }
            let _ = ml_emit_rt_call(mut m, sym, MT_VOID, a)
            if owned != 0 && ek == LK_OWNED_STR { ml_emit_drop_ptr_val(mut m, vp, "grace_str_free", "") }
        } else if k == HOP_IF_BEGIN {
            let cv = ml_emit_expr(mut m, ex)
            let tbb = mir_add_bb(mut m, g_ml_fid)
            let ebb = mir_add_bb(mut m, g_ml_fid)
            let dbb = mir_add_bb(mut m, g_ml_fid)
            ml_emit_br(mut m, cv, tbb, ebb)
            ml_switch_bb(tbb)
            if_else_bbs.push(ebb)
            if_end_bbs.push(dbb)
            if_has_else.push(0)
            if_lmarks.push(g_ml_loc_kind.len())
            if_dmarks.push(g_ml_drop_kind.len())
        } else if k == HOP_IF_ELSE {
            let top = if_else_bbs.len() - 1
            let ebb = if_else_bbs[top]
            let dbb = if_end_bbs[top]
            ml_emit_drops_from(mut m, if_dmarks[top], "")
            ml_drop_truncate(if_dmarks[top])
            ml_loc_truncate(if_lmarks[top])
            if_has_else[top] = 1
            ml_emit_jmp(mut m, dbb)
            ml_switch_bb(ebb)
        } else if k == HOP_IF_END {
            let ebb = if_else_bbs.pop()
            let dbb = if_end_bbs.pop()
            let he = if_has_else.pop()
            let lm = if_lmarks.pop()
            let dm = if_dmarks.pop()
            ml_emit_drops_from(mut m, dm, "")
            ml_drop_truncate(dm)
            ml_loc_truncate(lm)
            ml_emit_jmp(mut m, dbb)
            if he == 0 {
                ml_switch_bb(ebb)
                ml_emit_jmp(mut m, dbb)
            }
            ml_switch_bb(dbb)
        } else if k == HOP_FOR_BEGIN {
            let vname = op_s0.get(i)
            let lm = g_ml_loc_kind.len()
            let dm = g_ml_drop_kind.len()
            let slot = ml_alloc_slot(mut m, 8, 8)
            let hdr_bb = mir_add_bb(mut m, g_ml_fid)
            let bod_bb = mir_add_bb(mut m, g_ml_fid)
            let don_bb = mir_add_bb(mut m, g_ml_fid)
            if ex >= 0 && g_n_kind[ex] == NK_RANGE {
                let lo = if g_n_i0[ex] >= 0 { ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ex]), MT_I64) } else { ml_const_i64(mut m, 0) }
                let hi = if g_n_i1[ex] >= 0 { ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i1[ex]), MT_I64) } else { ml_const_i64(mut m, 0) }
                let cc = if g_n_i2[ex] != 0 { CC_SLE } else { CC_SLT }
                ml_store_slot(mut m, slot, MT_I64, 0, lo)
                ml_emit_jmp(mut m, hdr_bb)
                ml_switch_bb(hdr_bb)
                let cur = ml_load_slot(mut m, slot, MT_I64, 0)
                ml_emit_br_icmp(mut m, cc, cur, hi, bod_bb, don_bb)
                ml_switch_bb(bod_bb)
                ml_loc_push(vname, slot, LK_SCALAR, "")
            } else {
                let col_v = ml_ensure_ty(mut m, ml_emit_expr(mut m, ex), MT_PTR)
                let ck = ml_infer_expr_kind(ex)
                let lv = ml_collection_len(mut m, col_v, ck)
                ml_store_slot(mut m, slot, MT_I64, 0, ml_const_i64(mut m, 0))
                ml_emit_jmp(mut m, hdr_bb)
                ml_switch_bb(hdr_bb)
                let cur = ml_load_slot(mut m, slot, MT_I64, 0)
                ml_emit_br_icmp(mut m, CC_SLT, cur, lv, bod_bb, don_bb)
                ml_switch_bb(bod_bb)
                ml_bind_element(mut m, ex, col_v, ck, cur, vname)
            }
            for_hdr_bbs.push(hdr_bb)
            for_done_bbs.push(don_bb)
            for_slots.push(slot)
            for_lmarks.push(lm)
            for_dmarks.push(dm)
        } else if k == HOP_FOR_END {
            let hdr_bb = for_hdr_bbs.pop()
            let don_bb = for_done_bbs.pop()
            let slot = for_slots.pop()
            let lm = for_lmarks.pop()
            let dm = for_dmarks.pop()
            ml_emit_drops_from(mut m, dm, "")
            ml_drop_truncate(dm)
            let cur = ml_load_slot(mut m, slot, MT_I64, 0)
            let nxt = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ADD, MT_I64, 0, nxt, cur, ml_const_i64(mut m, 1), -1, 0)
            ml_store_slot(mut m, slot, MT_I64, 0, nxt)
            ml_emit_jmp(mut m, hdr_bb)
            ml_switch_bb(don_bb)
            ml_loc_truncate(lm)
        } else if k == HOP_STMT {
            ml_emit_stmt(mut m, ex)
        }
        i += 1
    }

    var fa = Vec[i64].with_capacity(1)
    fa.push(hptr)
    let result = ml_emit_rt_call(mut m, "grace_html_finish", MT_PTR, fa)
    let _ = ml_emit_rt_call(mut m, "grace_html_free", MT_VOID, fa)
    result
}

fn ml_ui_event_kind(name: str) -> i64 {
    if str.eq(name, "on_draw") { return LK_UI_CANVAS }
    if str.eq(name, "on_change") || str.eq(name, "on_input") || str.eq(name, "on_submit") ||
       str.eq(name, "on_message") || str.eq(name, "on_navigate") || str.eq(name, "on_url") ||
       str.eq(name, "on_select") { return LK_STR }
    if str.eq(name, "on_toggle") || str.eq(name, "on_hover") { return LK_BOOL }
    if str.eq(name, "on_slide") || str.eq(name, "on_scroll") { return LK_FLOAT }
    LK_UI_EVENT
}

fn ml_ui_callback_arity(expr: i64, name: str) -> i64 {
    if g_n_kind[expr] == NK_CLOSURE { return ast_clen(expr) }
    let kinds = ml_infer_expr_tkinds(expr)
    if str.starts_with(kinds, "fn:") { return str.parse_i64_or(str.slice(kinds, 3, str.len(kinds)), 0) }
    if ml_ui_event_kind(name) == LK_UI_EVENT { return 0 }
    1
}

fn ml_ui_style_id(mut m: MirMod, style: i64, expr: i64) -> i64 {
    let mid = g_mod_by_key.get_or("std.ui_pure", -1)
    if mid < 0 { return ml_error(mut m, expr, "UI styles require std.ui_pure") }
    let offset = g_ml_struct_foff.get_or(str.concat(mod_mangle(mid, "PureStyle"), ".id"), -1)
    if offset < 0 { return ml_error(mut m, expr, "missing PureStyle.id") }
    let id = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, id, style, -1, -1, offset)
    id
}

// Build nested elements in preorder in the same PureUiNode. A saved cursor
// identifies the parent even if the children resize the backing vectors.
fn ml_emit_ui_element(mut m: MirMod, vn: i64, parent: i64) -> i64 {
    let tag = g_n_s0.get(vn)
    let eid = g_n_s1.get(vn)
    let nattr: i64 = g_n_i0[vn]
    let cls_node: i64 = g_n_i1[vn]
    let cls = if cls_node >= 0 { g_n_s0.get(cls_node) } else { "" }
    var ea = Vec[i64].with_capacity(4)
    if parent >= 0 { ea.push(parent) }
    ea.push(ml_const_str(mut m, tag))
    ea.push(ml_const_str(mut m, eid))
    ea.push(ml_const_str(mut m, cls))
    var el = parent
    var cursor = -1
    if parent < 0 { el = ml_emit_rt_call(mut m, "grace_ui_elem", MT_PTR, ea) }
    else { cursor = ml_emit_rt_call(mut m, "grace_ui_begin_child", MT_I64, ea) }

    var ai: i64 = 0
    while ai < nattr {
        let attr = ast_child(vn, ai)
        let an = g_n_s0.get(attr)
        let av: i64 = g_n_i0[attr]
        let an_v = ml_const_str(mut m, an)
        if av < 0 {
            var pa = Vec[i64].with_capacity(3)
            pa.push(el); pa.push(an_v); pa.push(ml_const_i64(mut m, 1))
            let _ = ml_emit_rt_call(mut m, "grace_ui_set_prop_bool", MT_VOID, pa)
        } else {
            let ak = ml_infer_expr_kind(av)
            let val = if g_n_kind[av] == NK_CLOSURE {
                ml_emit_closure_val(mut m, av, ml_ui_event_kind(an), LK_SCALAR, false)
            } else { ml_emit_expr(mut m, av) }
            if g_ml_terminated != 0 { return -1 }
            var pa = Vec[i64].with_capacity(4)
            pa.push(el); pa.push(an_v)
            if lk_is_str(ak) {
                pa.push(ml_ensure_ty(mut m, val, MT_PTR))
                let _ = ml_emit_rt_call(mut m, "grace_ui_set_prop_str", MT_VOID, pa)
                ml_release_text_temp(mut m, av, val)
            } else if ak == LK_BOOL {
                pa.push(ml_ensure_ty(mut m, val, MT_I64))
                let _ = ml_emit_rt_call(mut m, "grace_ui_set_prop_bool", MT_VOID, pa)
            } else if ak == LK_FLOAT {
                pa.push(ml_ensure_ty(mut m, val, MT_F64))
                let _ = ml_emit_rt_call(mut m, "grace_ui_set_prop_f64", MT_VOID, pa)
            } else if ak == LK_UI_STYLE {
                var sa = Vec[i64].with_capacity(2)
                sa.push(el); sa.push(ml_ui_style_id(mut m, val, av))
                let _ = ml_emit_rt_call(mut m, "grace_ui_set_style", MT_VOID, sa)
            } else if ak == LK_FN {
                let arity = ml_ui_callback_arity(av, an)
                pa.push(ml_ensure_ty(mut m, val, MT_I64))
                pa.push(ml_const_i64(mut m, arity))
                let _ = ml_emit_rt_call(mut m, "grace_ui_set_prop_fn", MT_VOID, pa)
            } else {
                pa.push(ml_ensure_ty(mut m, val, MT_I64))
                let _ = ml_emit_rt_call(mut m, "grace_ui_set_prop_i64", MT_VOID, pa)
            }
        }
        ai += 1
    }
    var ci: i64 = nattr
    while ci < ast_clen(vn) && g_ml_terminated == 0 {
        ml_emit_ui_node_into(mut m, el, ast_child(vn, ci))
        ci += 1
    }
    if parent >= 0 && g_ml_terminated == 0 {
        ea.clear()
        ea.push(el)
        ea.push(cursor)
        let _ = ml_emit_rt_call(mut m, "grace_ui_end_child", MT_VOID, ea)
    }
    el
}

fn ml_emit_ui_node_into(mut m: MirMod, parent: i64, vn: i64) {
    let k: i64 = g_n_kind[vn]
    if k == NK_VNODE_ELEM {
        let _ = ml_emit_ui_element(mut m, vn, parent)
        return
    }
    if k == NK_VNODE_TEXT || k == NK_VNODE_RAW || k == NK_VNODE_COMP {
        let ex: i64 = g_n_i0[vn]
        let ek = ml_infer_expr_kind(ex)
        let owned = g_ml_infer_owned != 0
        let val = ml_emit_expr(mut m, ex)
        if g_ml_terminated != 0 { return }
        var a = Vec[i64].with_capacity(2)
        a.push(parent)
        if ek == LK_UINODE {
            a.push(val)
            let _ = ml_emit_rt_call(mut m, "grace_ui_append_child", MT_VOID, a)
            // append_child has copied the component tree. Never consume a
            // caller's named node or a component returning a borrowed alias.
            if owned && (g_n_kind[ex] == NK_CALL || g_n_kind[ex] == NK_METHOD_CALL || g_n_kind[ex] == NK_VIEW) {
                ml_emit_drop_ptr_val(mut m, val, "grace_ui_free", "")
            }
        } else if lk_is_str(ek) {
            a.push(ml_ensure_ty(mut m, val, MT_PTR))
            let _ = ml_emit_rt_call(mut m, "grace_ui_append_text", MT_VOID, a)
            ml_release_text_temp(mut m, ex, val)
        } else if ek == LK_FLOAT {
            var fmt = Vec[i64].with_capacity(2)
            fmt.push(val)
            fmt.push(ml_const_i64(mut m, -1))
            let text = ml_emit_rt_call(mut m, "grace_str_from_f64", MT_PTR, fmt)
            a.push(text)
            let _ = ml_emit_rt_call(mut m, "grace_ui_append_text", MT_VOID, a)
            ml_emit_drop_ptr_val(mut m, text, "grace_str_free", "")
        } else if ek == LK_BOOL {
            a.push(val)
            let _ = ml_emit_rt_call(mut m, "grace_ui_append_bool", MT_VOID, a)
        } else {
            a.push(ml_ensure_ty(mut m, val, MT_I64))
            let _ = ml_emit_rt_call(mut m, "grace_ui_append_i64", MT_VOID, a)
        }
        return
    }
    if k == NK_VNODE_IF {
        let cv = ml_emit_expr(mut m, g_n_i0[vn])
        let then_n: i64 = g_n_i1[vn]
        let total = ast_clen(vn)
        let tbb = mir_add_bb(mut m, g_ml_fid)
        let ebb = mir_add_bb(mut m, g_ml_fid)
        let dbb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br(mut m, cv, tbb, ebb)
        ml_switch_bb(tbb)
        let lm = g_ml_loc_kind.len()
        let dm = g_ml_drop_kind.len()
        var i: i64 = 0
        while i < then_n { ml_emit_ui_node_into(mut m, parent, ast_child(vn, i)); i += 1 }
        ml_emit_drops_from(mut m, dm, "")
        ml_drop_truncate(dm)
        ml_loc_truncate(lm)
        ml_emit_jmp(mut m, dbb)
        ml_switch_bb(ebb)
        while i < total { ml_emit_ui_node_into(mut m, parent, ast_child(vn, i)); i += 1 }
        ml_emit_drops_from(mut m, dm, "")
        ml_drop_truncate(dm)
        ml_loc_truncate(lm)
        ml_emit_jmp(mut m, dbb)
        ml_switch_bb(dbb)
        return
    }
    if k == NK_VNODE_FOR {
        let iter: i64 = g_n_i0[vn]
        let vname = g_n_s0.get(vn)
        let lm = g_ml_loc_kind.len()
        let slot = ml_alloc_slot(mut m, 8, 8)
        let hdr_bb = mir_add_bb(mut m, g_ml_fid)
        let bod_bb = mir_add_bb(mut m, g_ml_fid)
        let don_bb = mir_add_bb(mut m, g_ml_fid)
        let dm = g_ml_drop_kind.len()
        let range = g_n_kind[iter] == NK_RANGE
        var lo = ml_const_i64(mut m, 0)
        var hi = -1
        var collection = -1
        var ck = LK_SCALAR
        var cc = CC_SLT
        if range {
            if g_n_i0[iter] >= 0 { lo = ml_emit_expr(mut m, g_n_i0[iter]) }
            hi = ml_emit_expr(mut m, g_n_i1[iter])
            if g_n_i2[iter] != 0 { cc = CC_SLE }
        } else {
            ck = ml_infer_expr_kind(iter)
            collection = ml_emit_expr(mut m, iter)
            hi = ml_collection_len(mut m, collection, ck)
        }
        ml_store_slot(mut m, slot, MT_I64, 0, lo)
        ml_emit_jmp(mut m, hdr_bb)
        ml_switch_bb(hdr_bb)
        let cur = ml_load_slot(mut m, slot, MT_I64, 0)
        ml_emit_br_icmp(mut m, cc, cur, hi, bod_bb, don_bb)
        ml_switch_bb(bod_bb)
        if range { ml_loc_push(vname, slot, LK_SCALAR, "") }
        else { ml_bind_element(mut m, iter, collection, ck, cur, vname) }
        var i = 0
        while i < ast_clen(vn) { ml_emit_ui_node_into(mut m, parent, ast_child(vn, i)); i += 1 }
        ml_emit_drops_from(mut m, dm, "")
        ml_drop_truncate(dm)
        let nx = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ADD, MT_I64, 0, nx, cur, ml_const_i64(mut m, 1), -1, 0)
        ml_store_slot(mut m, slot, MT_I64, 0, nx)
        ml_emit_jmp(mut m, hdr_bb)
        ml_switch_bb(don_bb)
        ml_loc_truncate(lm)
        return
    }
    if k == NK_VNODE_STMT { ml_emit_stmt(mut m, g_n_i0[vn]) }
}

fn ml_emit_ui_view(mut m: MirMod, view_node: i64) -> i64 {
    let n = ast_clen(view_node)
    if n == 1 && g_n_kind[ast_child(view_node, 0)] == NK_VNODE_ELEM {
        return ml_emit_ui_element(mut m, ast_child(view_node, 0), -1)
    }
    let frag = ml_emit_rt_call(mut m, "grace_ui_fragment", MT_PTR, Vec[i64].new())
    var i: i64 = 0
    while i < n { ml_emit_ui_node_into(mut m, frag, ast_child(view_node, i)); i += 1 }
    frag
}

// Module declarations are indexed before lowering. Only calls and function-address
// uses enqueue a body. This keeps unrelated runtime facilities out of the image.
static mut g_ml_runtime: Dict = 0
static mut g_ml_str_fns: StrVec = 0
static mut g_ml_owner: Dict = 0

fn ml_error(mut m: MirMod, e: i64, why: str) -> i64 {
    diag_error("native_lowering", why, g_n_start[e], g_n_end[e], "")
    if g_ml_terminated != 0 { return -1 }
    ml_const_i64(mut m, 0)
}

pub fn ml_queue_fn(mut m: MirMod, name: str) -> i64 {
    let existing = mir_find_fn(m, name)
    if existing >= 0 { return existing }
    let sym = g_ml_runtime.get_or(name, name)
    let prior = mir_find_fn(m, sym)
    if prior >= 0 { return prior }
    let f = g_ml_defined_fns.get_or(sym, -1)
    if f < 0 { return -1 }
    let flags = g_n_i0[f]
    var mf = 0
    if (flags & FN_INLINE) != 0 { mf |= MF_INLINE }
    if (flags & FN_NOINLINE) != 0 { mf |= MF_NOINLINE }
    if (flags & FN_HOT) != 0 { mf |= MF_HOT }
    if (flags & FN_COLD) != 0 { mf |= MF_COLD }
    if (flags & FN_EXPORT) != 0 { mf |= MF_EXPORT }
    if g_ml_tail_fns.contains(sym) { mf |= MF_TAIL_CALLER }
    let sret = if ml_is_pair(g_ml_fn_ret_kind.get_or(sym, LK_SCALAR)) { 1 } else { 0 }
    let fid = mir_add_fn(mut m, sym, g_ml_fn_param_count.get_or(sym, 0) + sret, g_ml_fn_ret_mtys.get_or(sym, MT_VOID), mf)
    if str.starts_with(g_mod_key.get(g_n_mod[f]), "std.rt_") && str.starts_with(g_n_s0.get(f), "grace_") {
        m.fn_name_map.insert(g_n_s0.get(f), fid)
    }
    fid
}

fn ml_declare_fn(f: i64, owner: str) {
    let mid = g_n_mod[f]
    let raw = g_n_s0.get(f)
    let external = (g_n_i0[f] & FN_EXTERN) != 0
    if !external && g_n_i2[f] < 0 { return }
    var sym = mod_mangle(mid, raw)
    if str.len(owner) > 0 { sym = str.concat(owner, str.concat("_", raw)); g_ml_owner.set(sym, owner) }
    if external { sym = raw }
    if !external {
        g_ml_defined_fns.insert(sym, f)
        if (g_n_i0[f] & FN_EXPORT) != 0 {
            if g_link_platform == NATIVE_WEB && (g_n_i0[f] & FN_SERVER) != 0 {
                diag_error("server_export", "cannot export a server function to the browser", g_n_start[f], g_n_end[f], "")
            } else { g_ml_exports.push(sym) }
        }
        if str.starts_with(g_mod_key.get(mid), "std.rt_") && str.starts_with(raw, "grace_") {
            g_ml_runtime.set(raw, sym)
        }
        if ml_node_uses_become(g_n_i2[f]) { g_ml_tail_fns.insert(sym, 1) }
    }
    let rty = g_n_i1[f]
    var rk = ml_infer_type_node_kind(rty)
    var rmt = ml_type_node_to_mty(rty)
    if g_n_i3[f] >= 0 {
        g_ml_throwing_fns.insert(sym, 1)
        if rmt == MT_VOID || rmt == MT_BOOL { rmt = MT_I64 }
        if rmt == MT_F32 { rmt = MT_F64 }
    }
    let rst = ml_resolve_type_struct_in(rty, mid)
    let rtup = ml_encode_tuple_type_kinds(rty)
    let ve = ml_velem_from_type_in(rty, mid)
    if str.len(rst) > 0 { g_ml_fn_ret_stype.set(sym, rst) }
    if str.len(rtup) > 0 { g_ml_fn_ret_tkinds.set(sym, rtup) }
    if str.len(ve) > 0 { g_ml_fn_ret_velem.set(sym, ve); rk = LK_FLAT_VEC }
    if rty >= 0 && g_n_kind[rty] == NK_TY_REF { g_ml_fn_ret_is_ref.insert(sym, 1) }
    if str.eq(sym, "main") && rmt == MT_VOID { rmt = MT_I64 }
    if external { g_ml_ext_fn_ret_lk.insert(sym, rk) }
    else if rk == LK_STR { g_ml_str_fns.push(sym) }
    else if rk == LK_UINODE && ml_fn_returns_owned(f, LK_UINODE) { g_ml_ui_owned.insert(sym, 1) }
    g_ml_fn_ret_kind.insert(sym, rk)
    g_ml_fn_ret_mtys.insert(sym, rmt)
    let mask = ml_compute_fn_ref_mask(f)
    if mask != 0 { g_ml_fn_ref_mask.insert(sym, mask) }
    var mtys = StringBuilder.with_capacity(32)
    var np = 0
    var i = 0
    while i < ast_clen(f) {
        let p = ast_child(f, i)
        if g_n_kind[p] == NK_PARAM {
            let ty = g_n_i1[p]
            if np > 0 { mtys.push_byte(44) }
            var mt = ml_type_node_to_mty(ty)
            if mt == MT_VOID { mt = MT_I64 }
            if g_n_i2[p] != 0 || ml_param_is_ref_slot(p) { mt = MT_PTR }
            mtys.push_i64(mt)
            np += 1
        }
        i += 1
    }
    g_ml_fn_param_count.insert(sym, np)
    if np > 0 { g_ml_fn_param_mtys.set(sym, mtys.finish()) }
}

fn ml_layout_struct(it: i64, name: str) {
    let packed = (g_n_i0[it] & STRUCT_PACKED) != 0
    var off = 0
    var align = 1
    var i = 0
    g_ml_struct_flen.insert(name, ast_clen(it))
    while i < ast_clen(it) {
        let f = ast_child(it, i)
        let field = g_n_s0.get(f)
        let key = str.concat(name, str.concat(".", field))
        let ty = g_n_i0[f]
        let tag = ml_ftag_from_type_node(ty)
        let size = ml_ftag_size(tag)
        if !packed {
            if align < size { align = size }
            off = (off + size - 1) & -size
        }
        g_ml_struct_fidx.insert(key, i)
        g_ml_struct_foff.insert(key, off)
        g_ml_struct_ftag.insert(key, tag)
        g_ml_struct_fkind.insert(key, ml_infer_type_node_kind(ty))
        let st = ml_resolve_type_struct_in(ty, g_ml_cur_mod)
        let ve = ml_velem_from_type_in(ty, g_ml_cur_mod)
        if str.len(st) > 0 { g_ml_struct_fstype.set(key, st) }
        if str.len(ve) > 0 { g_ml_struct_fvelem.set(key, ve); g_ml_struct_fkind.insert(key, LK_FLAT_VEC) }
        off += size
        i += 1
    }
    g_ml_struct_size.insert(name, (off + align - 1) & -align)
    g_ml_struct_align.insert(name, align)
}

fn ml_prescan(root: i64) {
    var i = 0
    while i < ast_clen(root) {
        let it = ast_child(root, i)
        let mid = g_n_mod[it]
        g_ml_cur_mod = mid
        let k = g_n_kind[it]
        let raw = g_n_s0.get(it)
        let sym = mod_mangle(mid, raw)
        if k == NK_STRUCT {
            ml_layout_struct(it, sym)
        } else if k == NK_ENUM {
            let idx = g_ml_enum_names.len()
            g_ml_enum_names.push(sym)
            var j = 0
            while j < ast_clen(it) {
                let v = ast_child(it, j)
                let vn = g_n_s0.get(v)
                let key = str.concat(sym, str.concat(".", vn))
                g_ml_var_enum.insert(key, idx)
                g_ml_var_tag.insert(key, j)
                g_ml_var_arity.insert(key, g_n_i0[v])
                if !g_ml_var_fb_enum.contains(vn) { g_ml_var_fb_enum.insert(vn, idx) }
                j += 1
            }
            if j == 2 && g_n_i0[ast_child(it, 0)] == 0 && g_n_i0[ast_child(it, 1)] > 0 {
                g_ml_enum_niche.insert(sym, 1)
            }
        } else if k == NK_CONST {
            let e = g_n_i1[it]
            if e >= 0 && (g_n_kind[e] == NK_LIT_STR || g_n_kind[e] == NK_LIT_CSTR) {
                g_ml_const_str_idx.insert(sym, g_ml_const_str_val.len())
                g_ml_const_str_val.push(g_n_s0.get(e))
            } else { g_ml_const_i64.insert(sym, ml_eval_const_i64(e)) }
        } else if k == NK_STATIC {
            let ty = g_n_i0[it]
            g_ml_static_decl.insert(sym, it)
            let lk = ml_infer_type_node_kind(ty)
            g_ml_static_kind.insert(sym, lk)
            g_ml_static_mty.insert(sym, ml_lk_to_mty(lk))
            let st = ml_resolve_type_struct_in(ty, mid)
            let ve = ml_velem_from_type_in(ty, mid)
            if str.len(st) > 0 { g_ml_static_stype.set(sym, st) }
            if str.len(ve) > 0 { g_ml_static_velem.set(sym, ve); g_ml_static_kind.insert(sym, LK_FLAT_VEC) }
        } else if k == NK_FN {
            ml_declare_fn(it, "")
        } else if k == NK_IMPL || k == NK_EXTERN {
            var target = ""
            var ui_kind = LK_SCALAR
            if k == NK_IMPL {
                target = sym
                let nid = mod_resolve_local(mid, raw)
                if nid >= 0 && g_n_kind[nid] == NK_STRUCT { target = mod_mangle(g_res_mod, g_res_name) }
                if str.eq(g_mod_key.get(mid), "std.ui") ||
                    (str.eq(g_mod_key.get(mid), "std.web") && str.eq(raw, "UiNode")) {
                    ui_kind = lk_from_type_name(raw)
                }
            }
            var j = 0
            while j < ast_clen(it) {
                let member = ast_child(it, j)
                if ui_kind != LK_SCALAR && g_n_i2[member] < 0 {
                    let key = native_ui_symbol(ui_kind, g_n_s0.get(member))
                    if str.len(key) > 0 { g_ml_ui_methods.insert(key, member) }
                } else { ml_declare_fn(member, target) }
                j += 1
            }
        }
        i += 1
    }
    // Resolve wrappers independently of import order. Only promote a return
    // once every path is known to yield a newly allocated string.
    var changed = true
    while changed {
        changed = false
        i = g_ml_str_fns.len()
        while i > 0 {
            i -= 1
            let sym = g_ml_str_fns.get(i)
            if g_ml_fn_ret_kind.get_or(sym, LK_SCALAR) == LK_STR {
                let f = g_ml_defined_fns.get_or(sym, -1)
                g_ml_cur_mod = g_n_mod[f]
                if ml_fn_returns_owned_str(f) {
                    g_ml_fn_ret_kind.insert(sym, LK_OWNED_STR)
                    changed = true
                }
            }
        }
    }
}

fn ml_begin_fn(mut m: MirMod, fid: i64) {
    g_ml_fid = fid
    g_ml_entry_bb = mir_add_bb(mut m, fid)
    ml_switch_bb(g_ml_entry_bb)
    g_ml_alloca_anchor = -1
    g_ml_has_call = 0
    g_ml_fn_name = m.fn_names.get(fid)
    g_ml_fn_ret_mty = m.fn_ret_ty[fid]
    g_ml_fn_ret_lk = g_ml_fn_ret_kind.get_or(g_ml_fn_name, LK_SCALAR)
    g_ml_fn_ret_is_ref_cur = g_ml_fn_ret_is_ref.get_or(g_ml_fn_name, 0)
    g_ml_fn_throws = g_ml_throwing_fns.get_or(g_ml_fn_name, 0)
    g_ml_arena_depth = 0
    g_ml_want_raw_ref = 0
    ml_loc_truncate(0)
    ml_drop_truncate(0)
    ml_defer_truncate(0)
    g_ml_ret_vars.clear()
}

fn ml_finalize_fn_blocks(mut m: MirMod, fid: i64) {
    if g_ml_has_call == 0 { m.fn_flags[fid] |= MF_LEAF }
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_first[bb] < 0 { mir_mark_bb_dead(mut m, bb) }
        bb = m.bb_fn_next[bb]
    }
}

fn ml_lower_body(mut m: MirMod, fid: i64, f: i64, root: i64) {
    ml_begin_fn(mut m, fid)
    g_ml_cur_mod = g_n_mod[f]
    let test_body = g_n_kind[f] == NK_TEST
    if g_link_platform == NATIVE_WEB && !test_body && (g_n_i0[f] & FN_SERVER) != 0 {
        // Also guard indirect calls through a function reference. Never
        // traverse the original body or queue any of its dependencies.
        ml_emit_trap(mut m, "server_only", "invoke server functions through .rpc in the browser")
        ml_finalize_fn_blocks(mut m, fid)
        return
    }
    let body = if test_body { g_n_i0[f] } else { g_n_i2[f] }
    ml_scan_returned_vars(body)
    let owner = g_ml_owner.get_or(g_ml_fn_name, "")
    var args = Vec[i64].with_capacity(m.fn_nparams[fid])
    var i = 0
    while i < m.fn_nparams[fid] {
        let mt = ml_fn_param_mty_at(g_ml_fn_name, i)
        let v = mir_new_vreg(mut m, mt)
        g_ml_alloca_anchor = mir_emit(mut m, g_ml_cur_bb, MOP_ARG, mt, 0, v, -1, -1, -1, i)
        args.push(v)
        i += 1
    }
    var j = 0
    i = 0
    while i < ast_clen(f) && j < args.len() {
        let p = ast_child(f, i)
        if g_n_kind[p] == NK_PARAM {
            let ty = g_n_i1[p]
            let kind = ml_infer_type_node_kind(ty)
            let st = if g_n_i2[p] != 0 { owner } else { ml_resolve_type_struct_in(ty, g_ml_cur_mod) }
            let refslot = if ml_param_is_ref_slot(p) { 1 } else { 0 }
            let mt = m.vreg_ty[args[j]]
            let sub = ml_lk_to_vsub(kind)
            let slot = ml_value_slot(mut m, mt, sub)
            ml_store_slot(mut m, slot, mt, sub, args[j])
            ml_loc_push_all(g_n_s0.get(p), slot, kind, mt, sub, st, ml_encode_tuple_type_kinds(ty), ml_velem_from_type_in(ty, g_ml_cur_mod), refslot)
            j += 1
        }
        i += 1
    }
    if g_link_platform != NATIVE_WEB && str.eq(g_ml_fn_name, "main") { mir_rpc_register(mut m, root) }
    let result = if g_ml_fn_ret_is_ref_cur != 0 { ml_emit_ref_expr(mut m, body) } else { ml_emit_expr(mut m, body) }
    if g_ml_terminated == 0 { ml_emit_ret_ok(mut m, result) }
    ml_finalize_fn_blocks(mut m, fid)
}

fn ml_test_main(mut m: MirMod, root: i64) {
    let fid = mir_add_fn(mut m, "main", 0, MT_I64, MF_EXPORT)
    ml_begin_fn(mut m, fid)
    if g_link_platform != NATIVE_WEB { mir_rpc_register(mut m, root) }
    var i = 0
    var count = 0
    while i < ast_clen(root) {
        let it = ast_child(root, i)
        if g_n_kind[it] == NK_TEST {
            let sym = str.concat("__grace_test_", str.from_i64(count))
            g_ml_defined_fns.insert(sym, it)
            let tfid = mir_add_fn(mut m, sym, 0, MT_VOID, 0)
            let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL, MT_VOID, -1, -1, tfid, Vec[i64].new())
            var a = Vec[i64].with_capacity(1)
            a.push(ml_const_str(mut m, str.concat("  ok: ", g_n_s0.get(it))))
            let _ = ml_emit_rt_call(mut m, "grace_println_str", MT_VOID, a)
            count += 1
        }
        i += 1
    }
    var args = Vec[i64].with_capacity(1)
    args.push(ml_const_str(mut m, str.concat("test result: ok. ", str.concat(str.from_i64(count), " passed; 0 failed"))))
    let _ = ml_emit_rt_call(mut m, "grace_println_str", MT_VOID, args)
    ml_emit_ret_ok(mut m, ml_const_i64(mut m, 0))
    ml_finalize_fn_blocks(mut m, fid)
}

pub fn mir_lower_module(mod_node: i64, checked_arith: bool, is_test_runner: bool) -> MirMod {
    ml_init()
    g_ml_str_fns = StrVec.with_capacity(128)
    g_ml_runtime = Dict.with_capacity(512)
    g_ml_owner = Dict.with_capacity(128)
    g_ml_checked_arith = if checked_arith { 1 } else { 0 }
    var m = mir_new()
    ml_prescan(mod_node)
    if is_test_runner { ml_test_main(mut m, mod_node) }
    else { let _ = ml_queue_fn(mut m, "main") }
    let _ = ml_queue_fn(mut m, "grace_rt_init")
    var i = 0
    while i < g_ml_exports.len() {
        let _ = ml_queue_fn(mut m, g_ml_exports.get(i))
        i += 1
    }
    var fid = 0
    while fid < m.fn_names.len() {
        let f = g_ml_defined_fns.get_or(m.fn_names.get(fid), -1)
        if f >= 0 && m.fn_entry_bb[fid] < 0 { ml_lower_body(mut m, fid, f, mod_node) }
        fid += 1
    }
    // Keep canonical module names throughout lowering. Once calls point to
    // MIR IDs, publish exactly the declared names at the export boundary.
    i = 0
    while i < g_ml_exports.len() {
        let sym = g_ml_exports.get(i)
        let f = g_ml_defined_fns.get_or(sym, -1)
        let name = g_n_s0.get(f)
        let id = mir_find_fn(m, sym)
        let prior = mir_find_fn(m, name)
        if prior >= 0 && prior != id {
            diag_error("duplicate_export", str.concat("duplicate exported function ", name), g_n_start[f], g_n_end[f], "")
        } else {
            m.fn_names.set(id, name)
            m.fn_name_map.insert(name, id)
        }
        i += 1
    }
    m
}

// Non-lexical last-use scan for early RAII drops of pure memory containers
// (e.g. drops 32 MiB `Bytes` buffer right after Base64 encode, before decode)
// plus safe last-use ownership transfer of owned `str` locals into `json.parse`.

fn ml_nll_can_early_drop(dk: i64) -> bool {
    dk == LK_OWNED_STR || dk == LK_VEC || dk == LK_STACK_VEC ||
        dk == LK_FLAT_VEC || dk == LK_STACK_FLAT_VEC ||
        dk == LK_BYTES || dk == LK_STACK_BYTES ||
        dk == LK_HASHMAP || dk == LK_HASHSET || dk == LK_STRMAP ||
        dk == LK_BITSET || dk == LK_DEQUE || dk == LK_HEAP ||
        dk == LK_SB || dk == LK_STRVEC || dk == LK_DICT ||
        dk == LK_JSON || dk == LK_JSON_BUILDER || dk == LK_REGEX
}

fn ml_is_json_parse_call(e: i64) -> bool {
    if e < 0 || g_n_kind[e] != NK_METHOD_CALL || ast_clen(e) != 1 { return false }
    if !str.eq(g_n_s0.get(e), "parse") { return false }
    let target = native_std_symbol("grace_json___parse_owned")
    if str.len(target) == 0 || !g_ml_defined_fns.contains(target) { return false }
    let r = g_n_i0[e]
    if r < 0 { return false }
    if g_n_kind[r] == NK_PATH {
        let name = g_n_s0.get(r)
        if ml_loc_find(name) >= 0 { return false }
        let mid = mod_resolve_alias(g_ml_cur_mod, name)
        if mid >= 0 {
            let mk = g_mod_key.get(mid)
            return str.eq(mk, "std.json") || str.eq(mk, "std.json_pure")
        }
        let nid = mod_resolve_local(g_ml_cur_mod, name)
        if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
            let mk = g_mod_key.get(g_res_mod)
            return (str.eq(mk, "std.json") && str.eq(g_res_name, "JsonDoc")) ||
                (str.eq(mk, "std.json_pure") && str.eq(g_res_name, "PureJsonDoc"))
        }
        return str.eq(name, "JsonDoc")
    }
    if g_n_kind[r] == NK_FIELD_ACCESS && g_n_kind[g_n_i0[r]] == NK_PATH {
        let mid = mod_resolve_alias(g_ml_cur_mod, g_n_s0.get(g_n_i0[r]))
        if mid >= 0 {
            let mk = g_mod_key.get(mid)
            let fld = g_n_s0.get(r)
            return (str.eq(mk, "std.json") && str.eq(fld, "JsonDoc")) ||
                (str.eq(mk, "std.json_pure") && str.eq(fld, "PureJsonDoc"))
        }
    }
    false
}

fn ml_nll_pin_returned_paths(e: i64, mut pinned: StrMap) {
    if e < 0 { return }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH {
        pinned.insert(g_n_s0.get(e), 1)
    } else if k == NK_FIELD_ACCESS || k == NK_INDEX {
        ml_nll_pin_returned_paths(g_n_i0[e], mut pinned)
    } else if k == NK_BLOCK {
        ml_nll_pin_returned_paths(g_n_i0[e], mut pinned)
    } else if k == NK_IF {
        ml_nll_pin_returned_paths(g_n_i1[e], mut pinned)
        ml_nll_pin_returned_paths(g_n_i2[e], mut pinned)
    } else if k == NK_MATCH {
        var ai: i64 = 0
        while ai < ast_clen(e) {
            ml_nll_pin_returned_paths(g_n_i2[ast_child(e, ai)], mut pinned)
            ai += 1
        }
    } else if k == NK_BINARY && g_n_i0[e] == BOP_COALESCE {
        ml_nll_pin_returned_paths(g_n_i1[e], mut pinned)
        ml_nll_pin_returned_paths(g_n_i2[e], mut pinned)
    }
}

fn ml_nll_safe_mod_call(r: i64) -> bool {
    if r < 0 || g_n_kind[r] != NK_PATH { return false }
    let nm = g_n_s0.get(r)
    if ml_loc_find(nm) >= 0 { return false }
    let mid = mod_resolve_alias(g_ml_cur_mod, nm)
    if mid < 0 { return false }
    let mk = g_mod_key.get(mid)
    str.eq(mk, "std.enc") || str.eq(mk, "std.crypto") || str.eq(mk, "std.crypto_pure") ||
        str.eq(mk, "std.hash") || str.eq(mk, "std.fs") || str.eq(mk, "std.str") ||
        str.eq(mk, "std.json") || str.eq(mk, "std.json_pure") || str.eq(mk, "std.bits") ||
        str.eq(mk, "std.io") || str.eq(mk, "std.sort")
}

fn ml_nll_scan_node(id: i64, stmt_idx: i64, mut last_use: StrMap, mut pinned: StrMap) {
    if id < 0 { return }
    let k: i64 = g_n_kind[id]
    if k == NK_PATH {
        let nm = g_n_s0.get(id)
        if stmt_idx < 0 { pinned.insert(nm, 1) }
        else { last_use.insert(nm, stmt_idx) }
        return
    }
    if k == NK_UNARY {
        let op: i64 = g_n_i0[id]
        if op == UOP_TAKE || op == UOP_MUT {
            ml_nll_pin_returned_paths(g_n_i1[id], mut pinned)
        }
        ml_nll_scan_node(g_n_i1[id], stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_BINARY {
        ml_nll_scan_node(g_n_i1[id], stmt_idx, mut last_use, mut pinned)
        ml_nll_scan_node(g_n_i2[id], stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_ASSIGN {
        let t: i64 = g_n_i1[id]
        let v: i64 = g_n_i2[id]
        if t >= 0 && g_n_kind[t] == NK_PATH { pinned.insert(g_n_s0.get(t), 1) }
        if v >= 0 && g_n_kind[v] == NK_PATH { pinned.insert(g_n_s0.get(v), 1) }
        ml_nll_pin_returned_paths(v, mut pinned)
        ml_nll_scan_node(t, stmt_idx, mut last_use, mut pinned)
        ml_nll_scan_node(v, stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_INDEX || k == NK_RANGE || k == NK_CATCH {
        ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        ml_nll_scan_node(g_n_i1[id], stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_FIELD_ACCESS || k == NK_CAST || k == NK_IS || k == NK_TRY ||
        k == NK_BECOME || k == NK_COMPTIME
    {
        ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_RETURN || k == NK_THROW || k == NK_BREAK {
        ml_nll_pin_returned_paths(g_n_i0[id], mut pinned)
        ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_HANDLE || k == NK_WITH {
        ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        var i: i64 = 0
        while i < ast_clen(id) {
            ml_nll_scan_node(ast_child(id, i), -1, mut last_use, mut pinned)
            i += 1
        }
        return
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[id]
        // Any arbitrary user function call may stash a shallow container header
        // into a `mut` parameter, a global, or its returned struct. Only known
        // non-aliasing print builtins leave arguments unpinned.
        var non_aliasing = false
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let cn = g_n_s0.get(cal)
            if str.eq(cn, "println") || str.eq(cn, "print") || str.eq(cn, "eprintln") ||
                str.eq(cn, "eprint") || str.eq(cn, "assert")
            {
                non_aliasing = true
            }
        }
        ml_nll_scan_node(cal, stmt_idx, mut last_use, mut pinned)
        var i: i64 = 0
        while i < ast_clen(id) {
            let ch = ast_child(id, i)
            let av: i64 = g_n_i0[ch]
            if !non_aliasing || g_n_i1[ch] != 0 {
                ml_nll_scan_node(av, -1, mut last_use, mut pinned)
            } else {
                ml_nll_scan_node(av, stmt_idx, mut last_use, mut pinned)
            }
            i += 1
        }
        return
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[id]
        let mth = g_n_s0.get(id)
        let is_raw_mem = r >= 0 && g_n_kind[r] == NK_PATH &&
            (str.eq(g_n_s0.get(r), "__mem") || str.eq(g_n_s0.get(r), "__sys") || str.eq(g_n_s0.get(r), "__atomic"))
        let is_json_p = ml_is_json_parse_call(id)
        let is_safe_mod = ml_nll_safe_mod_call(r)
        var has_mut_arg = false
        var ai: i64 = 0
        while ai < ast_clen(id) {
            let ch = ast_child(id, ai)
            if g_n_i1[ch] != 0 { has_mut_arg = true; break }
            ai += 1
        }
        let is_borrow_arg = is_raw_mem || has_mut_arg || !is_safe_mod ||
            (!is_json_p && str.eq(mth, "parse"))
        let is_borrow_recv = str.eq(mth, "json") || str.eq(mth, "data_ptr") ||
            str.eq(mth, "as_ptr") || str.eq(mth, "ptr") || str.eq(mth, "raw_ptr") ||
            str.eq(mth, "as_bytes") || str.eq(mth, "as_str") || str.eq(mth, "view") ||
            str.eq(mth, "iter")
        if is_borrow_recv {
            ml_nll_scan_node(r, -1, mut last_use, mut pinned)
        } else {
            ml_nll_scan_node(r, stmt_idx, mut last_use, mut pinned)
        }
        var i: i64 = 0
        while i < ast_clen(id) {
            let ch = ast_child(id, i)
            let av: i64 = g_n_i0[ch]
            if is_borrow_arg || g_n_i1[ch] != 0 {
                ml_nll_scan_node(av, -1, mut last_use, mut pinned)
            } else {
                ml_nll_scan_node(av, stmt_idx, mut last_use, mut pinned)
            }
            i += 1
        }
        return
    }
    if k == NK_BLOCK {
        var i: i64 = 0
        while i < ast_clen(id) { ml_nll_scan_node(ast_child(id, i), stmt_idx, mut last_use, mut pinned); i += 1 }
        ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        let by_ref = g_n_i2[id] != 0 || (g_n_i0[id] >= 0 && g_n_kind[g_n_i0[id]] == NK_TY_REF)
        if by_ref {
            ml_nll_scan_node(g_n_i1[id], -1, mut last_use, mut pinned)
        } else {
            ml_nll_pin_returned_paths(g_n_i1[id], mut pinned)
            ml_nll_scan_node(g_n_i1[id], stmt_idx, mut last_use, mut pinned)
        }
        return
    }
    if k == NK_STMT_EXPR {
        ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_STMT_ASSERT || k == NK_STMT_CHECK {
        ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        ml_nll_scan_node(g_n_i1[id], stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_STMT_DEFER {
        // Pin all locals referenced inside `defer`/`errdefer` until block exit!
        ml_nll_scan_node(g_n_i0[id], -1, mut last_use, mut pinned)
        return
    }
    if k == NK_IF {
        ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        ml_nll_scan_node(g_n_i1[id], stmt_idx, mut last_use, mut pinned)
        ml_nll_scan_node(g_n_i2[id], stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_WHILE || k == NK_FOR {
        ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        ml_nll_scan_node(g_n_i1[id], stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_LOOP {
        ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_MATCH {
        ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        var i: i64 = 0
        while i < ast_clen(id) {
            let arm = ast_child(id, i)
            ml_nll_scan_node(g_n_i1[arm], stmt_idx, mut last_use, mut pinned)
            ml_nll_scan_node(g_n_i2[arm], stmt_idx, mut last_use, mut pinned)
            i += 1
        }
        return
    }
    if k == NK_VNODE_ELEM || k == NK_VNODE_IF || k == NK_VNODE_FOR {
        if k == NK_VNODE_IF || k == NK_VNODE_FOR {
            ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        }
        var j: i64 = 0
        while j < ast_clen(id) { ml_nll_scan_node(ast_child(id, j), stmt_idx, mut last_use, mut pinned); j += 1 }
        return
    }
    if k == NK_VATTR || k == NK_VNODE_TEXT || k == NK_VNODE_RAW || k == NK_VNODE_COMP || k == NK_VNODE_CODE || k == NK_VNODE_STMT {
        ml_nll_scan_node(g_n_i0[id], stmt_idx, mut last_use, mut pinned)
        return
    }
    if k == NK_INTERP_STR || k == NK_ARRAY_LIT || k == NK_TUPLE || k == NK_STRUCT_LIT || k == NK_VIEW {
        let pin_elems = k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE
        var i: i64 = 0
        while i < ast_clen(id) {
            let ch = ast_child(id, i)
            let ev = if g_n_kind[ch] == NK_ARG { g_n_i0[ch] } else { ch }
            if pin_elems { ml_nll_pin_returned_paths(ev, mut pinned) }
            ml_nll_scan_node(ev, stmt_idx, mut last_use, mut pinned)
            i += 1
        }
        return
    }
    if k == NK_CLOSURE || k == NK_HANDLER || k == NK_FN {
        if k == NK_CLOSURE {
            ml_nll_scan_node(g_n_i0[id], -1, mut last_use, mut pinned)
        } else if k == NK_FN {
            ml_nll_scan_node(g_n_i2[id], -1, mut last_use, mut pinned)
        } else {
            var i: i64 = 0
            while i < ast_clen(id) { ml_nll_scan_node(ast_child(id, i), -1, mut last_use, mut pinned); i += 1 }
        }
        return
    }
}

// Safely transfers ownership of a last-use, non-pinned local `LK_OWNED_STR`
// (which this block was already scheduled to `grace_str_free`) directly into
// `PureJsonDoc.__parse_owned`, eliminating a full input copy and halving peak RSS.
fn ml_try_emit_json_parse_owned(
    mut m: MirMod, e: i64, dm: i64, stmt_idx: i64, is_tail: bool,
    last_use: StrMap, pinned: StrMap,
) -> i64 {
    if !ml_is_json_parse_call(e) { return -1 }
    let arg = g_n_i0[ast_child(e, 0)]
    if arg < 0 || g_n_kind[arg] != NK_PATH { return -1 }
    let aname = g_n_s0.get(arg)
    if pinned.contains(aname) || g_ml_ret_vars.contains(aname) { return -1 }
    if !is_tail && last_use.get_or(aname, -1) != stmt_idx { return -1 }
    var di: i64 = g_ml_drop_kind.len() - 1
    while di >= dm {
        if g_ml_drop_kind[di] == LK_OWNED_STR && str.eq(g_ml_drop_name.get(di), aname) {
            let v = ml_emit_expr(mut m, arg)
            if g_ml_terminated != 0 { return -1 }
            ml_store_slot(mut m, g_ml_drop_slot[di], MT_PTR, 0, ml_zero_val(mut m, MT_PTR, 0))
            g_ml_drop_kind[di] = 0
            var args = Vec[i64].with_capacity(1)
            args.push(v)
            return ml_emit_rt_call(mut m, "grace_json___parse_owned", MT_PTR, args)
        }
        di -= 1
    }
    -1
}

// Lexical scopes own their local slots, deferred expressions and drop lists.
// Exit edges run the appropriate cleanups before transferring control.
fn ml_emit_block(mut m: MirMod, blk: i64, want_ref: bool) -> i64 {
    let lm = g_ml_loc_kind.len()
    let dm = g_ml_drop_kind.len()
    let df = g_ml_defer_expr.len()
    let n = ast_clen(blk)

    var last_use = StrMap.with_capacity(16)
    var pinned = StrMap.with_capacity(8)
    var declared = StrMap.with_capacity(16)
    var i: i64 = 0
    while i < n {
        let st = ast_child(blk, i)
        let sk: i64 = g_n_kind[st]
        if sk == NK_STMT_LET || sk == NK_STMT_VAR {
            let bn = g_n_s0.get(st)
            if str.len(bn) > 0 {
                if declared.contains(bn) { pinned.insert(bn, 1) }
                else { declared.insert(bn, 1) }
            }
            let by_ref = g_n_i2[st] != 0 || (g_n_i0[st] >= 0 && g_n_kind[g_n_i0[st]] == NK_TY_REF)
            if by_ref { ml_nll_scan_node(g_n_i1[st], -1, mut last_use, mut pinned) }
            else { ml_nll_pin_returned_paths(g_n_i1[st], mut pinned) }
        }
        ml_nll_scan_node(st, i, mut last_use, mut pinned)
        i += 1
    }
    let tail = g_n_i0[blk]
    let tail_json_owned = !want_ref && tail >= 0 && ml_is_json_parse_call(tail)
    if tail >= 0 {
        if tail_json_owned {
            let jarg = g_n_i0[ast_child(tail, 0)]
            if jarg >= 0 && g_n_kind[jarg] == NK_PATH {
                last_use.insert(g_n_s0.get(jarg), n)
            } else {
                ml_nll_scan_node(tail, -1, mut last_use, mut pinned)
            }
        } else {
            ml_nll_scan_node(tail, -1, mut last_use, mut pinned)
        }
    }

    i = 0
    while i < n && g_ml_terminated == 0 {
        ml_emit_stmt_nll(mut m, ast_child(blk, i), dm, i, last_use, pinned)
        if g_ml_terminated == 0 {
            // Early non-lexical drop of any pure container owned by this block whose last use was `i`!
            var di: i64 = g_ml_drop_kind.len() - 1
            while di >= dm {
                let dk: i64 = g_ml_drop_kind[di]
                if dk != 0 && ml_nll_can_early_drop(dk) {
                    let dnm = g_ml_drop_name.get(di)
                    if !pinned.contains(dnm) && last_use.get_or(dnm, -1) == i {
                        ml_emit_drop_one(mut m, dk, g_ml_drop_slot[di], g_ml_drop_sfn.get(di))
                        g_ml_drop_kind[di] = 0
                    }
                }
                di -= 1
            }
        }
        i += 1
    }
    var v = -1
    if g_ml_terminated == 0 {
        if want_ref && tail >= 0 {
            v = ml_emit_ref_expr(mut m, tail)
        } else {
            if tail_json_owned {
                v = ml_try_emit_json_parse_owned(mut m, tail, dm, n, true, last_use, pinned)
            }
            if v < 0 && g_ml_terminated == 0 {
                v = ml_emit_expr(mut m, tail)
            }
        }
    }
    if g_ml_terminated == 0 {
        let skip = if tail >= 0 && g_n_kind[tail] == NK_PATH { g_n_s0.get(tail) } else { "" }
        ml_emit_defers_from(mut m, df, false)
        ml_emit_drops_from(mut m, dm, skip)
    }
    ml_loc_truncate(lm)
    ml_drop_truncate(dm)
    ml_defer_truncate(df)
    v
}

fn ml_emit_stmt_nll(mut m: MirMod, s: i64, dm: i64, stmt_idx: i64, last_use: StrMap, pinned: StrMap) {
    if s < 0 || g_ml_terminated != 0 { return }
    let k = g_n_kind[s]
    let a = g_n_i0[s]
    let b = g_n_i1[s]
    if k == NK_STMT_EXPR { let _ = ml_emit_expr(mut m, a); return }
    if k == NK_STMT_DEFER { ml_defer_push(a, b); return }
    if k == NK_STMT_CHECK || k == NK_STMT_ASSERT {
        let cond = ml_emit_expr(mut m, a)
        if g_ml_terminated != 0 { return }
        let ok = mir_add_bb(mut m, g_ml_fid)
        let fail = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br(mut m, cond, ok, fail)
        ml_switch_bb(fail)
        if k == NK_STMT_CHECK {
            let _ = ml_emit_expr(mut m, b)
            ml_emit_jmp(mut m, ok)
        } else {
            let msg = if b >= 0 && g_n_kind[b] == NK_LIT_STR { g_n_s0.get(b) } else {
                str.concat("assertion failed at ", ast_format_loc(g_n_start[s]))
            }
            ml_emit_trap(mut m, "assertion_failed", msg)
        }
        ml_switch_bb(ok)
        return
    }
    if k != NK_STMT_VAR && k != NK_STMT_LET { let _ = ml_error(mut m, s, "unknown statement"); return }
    let name = g_n_s0.get(s)
    let pat = g_n_i3[s]
    var tk = ml_encode_tuple_type_kinds(a)
    if str.len(tk) == 0 { tk = ml_infer_expr_tkinds(b) }
    if pat >= 0 && g_n_kind[pat] == NK_PAT_TUPLE {
        let v = ml_emit_expr(mut m, b)
        if g_ml_terminated == 0 { ml_bind_pat(mut m, pat, v, tk) }
        return
    }
    if str.len(name) == 0 || str.eq(name, "_") { let _ = ml_emit_expr(mut m, b); return }
    let by_ref = g_n_i2[s] != 0 || (a >= 0 && g_n_kind[a] == NK_TY_REF)
    var ve = ml_velem_from_type_in(a, g_ml_cur_mod)
    if !by_ref {
        let su = ml_try_stack_unbox(mut m, name, b, ve)
        if su >= 0 {
            ml_loc_push_all(name, su, g_ml_su_kind, MT_PTR, 0, "", "", g_ml_su_velem, 0)
            ml_drop_push(name, g_ml_su_kind, su)
            return
        }
    }
    if str.len(ve) == 0 { ve = ml_infer_expr_velem(b) }
    var kind = ml_infer_expr_kind(b)
    let owned = g_ml_infer_owned
    let declared = ml_infer_type_node_kind(a)
    if declared != LK_SCALAR { kind = declared }
    var st = ml_resolve_type_struct_in(a, g_ml_cur_mod)
    if str.len(st) == 0 { st = ml_infer_expr_stype(b) }
    if str.len(ve) > 0 && lk_is_vec(kind) { kind = LK_FLAT_VEC }
    if (k == NK_STMT_VAR || by_ref) && kind == LK_OWNED_STR { kind = LK_STR }
    var v = -1
    if by_ref {
        v = ml_emit_ref_expr(mut m, b)
    } else {
        if stmt_idx >= 0 {
            v = ml_try_emit_json_parse_owned(mut m, b, dm, stmt_idx, false, last_use, pinned)
        }
        if v < 0 && g_ml_terminated == 0 {
            v = ml_emit_expr(mut m, b)
        }
    }
    if g_ml_terminated != 0 { return }
    var mt = ml_lk_to_mty(kind)
    if by_ref || str.len(st) > 0 { mt = MT_PTR }
    let sub = ml_lk_to_vsub(kind)
    let slot = ml_value_slot(mut m, mt, sub)
    ml_store_slot(mut m, slot, mt, sub, v)
    ml_loc_push_all(name, slot, kind, mt, sub, st, tk, ve, if by_ref { 1 } else { 0 })
    if !by_ref && owned != 0 && !g_ml_ret_vars.contains(name) {
        let drop = ml_struct_drop_sym(st)
        if str.len(drop) > 0 { ml_drop_push_sfn(name, LK_STRUCT_DROP, slot, drop) }
        else if str.len(ml_drop_sym(kind)) > 0 { ml_drop_push(name, kind, slot) }
    }
}

fn ml_emit_stmt(mut m: MirMod, s: i64) {
    let empty = StrMap.new()
    ml_emit_stmt_nll(mut m, s, 0, -1, empty, empty)
}

fn ml_emit_if(mut m: MirMod, e: i64, want_ref: bool) -> i64 {
    let lm = g_ml_loc_kind.len()
    let yes = mir_add_bb(mut m, g_ml_fid)
    let no = mir_add_bb(mut m, g_ml_fid)
    let join_bb = mir_add_bb(mut m, g_ml_fid)
    let kind = ml_infer_expr_kind(e)
    let ty = if want_ref { MT_PTR } else { ml_lk_to_mty(kind) }
    let sub = if want_ref { 0 } else { ml_lk_to_vsub(kind) }
    let slot = ml_value_slot(mut m, ty, sub)
    ml_emit_condition(mut m, g_n_i0[e], yes, no)
    ml_switch_bb(yes)
    let y = if want_ref { ml_emit_ref_expr(mut m, g_n_i1[e]) } else { ml_emit_expr(mut m, g_n_i1[e]) }
    let yes_live = g_ml_terminated == 0
    ml_store_slot(mut m, slot, ty, sub, y)
    ml_emit_jmp(mut m, join_bb)
    ml_loc_truncate(lm)
    ml_switch_bb(no)
    let n = if want_ref { ml_emit_ref_expr(mut m, g_n_i2[e]) } else { ml_emit_expr(mut m, g_n_i2[e]) }
    let no_live = g_ml_terminated == 0
    ml_store_slot(mut m, slot, ty, sub, n)
    ml_emit_jmp(mut m, join_bb)
    if !yes_live && !no_live { return -1 }
    ml_switch_bb(join_bb)
    ml_load_slot(mut m, slot, ty, sub)
}

fn ml_collection_len(mut m: MirMod, collection: i64, ck: i64) -> i64 {
    if lk_is_str(ck) {
        var args = Vec[i64].with_capacity(1)
        args.push(collection)
        return ml_emit_rt_call(mut m, "grace_str_len", MT_I64, args)
    }
    ml_emit_field_load(mut m, collection, 8, FT_I64, LK_SCALAR)
}

fn ml_bind_element(mut m: MirMod, it: i64, collection: i64, ck: i64, v: i64, name: str) {
    let ve = ml_infer_expr_velem(it)
    var tag = FT_I64
    var kind = LK_SCALAR
    var st = ""
    var size = 8
    if lk_is_bytes(ck) || lk_is_str(ck) { tag = FT_U8; size = 1 }
    if ck == LK_STRVEC { kind = LK_STR }
    if lk_is_flat_vec(ck) {
        tag = ml_velem_ftag(ve)
        size = ml_velem_size(ve)
        kind = ml_velem_elem_lk(ve)
        if ml_velem_is_struct(ve) { st = ml_velem_struct_name(ve) }
    }
    let dp = if lk_is_str(ck) { collection } else { ml_load_slot(mut m, collection, MT_PTR, 0) }
    let off = ml_emit_arith_op(mut m, BOP_MUL, v, ml_const_i64(mut m, size))
    let ptr = ml_emit_arith_op(mut m, BOP_ADD, dp, off)
    let val = if str.len(st) > 0 { ptr } else { ml_emit_field_load(mut m, ptr, 0, tag, kind) }
    let elem = ml_alloc_slot(mut m, 8, 8)
    ml_store_slot(mut m, elem, ml_lk_to_mty(kind), 0, val)
    ml_loc_push(name, elem, kind, st)
}

fn ml_emit_loop(mut m: MirMod, e: i64) -> i64 {
    let k = g_n_kind[e]
    let lm = g_ml_loc_kind.len()
    let it = g_n_i0[e]
    let head = mir_add_bb(mut m, g_ml_fid)
    let body = mir_add_bb(mut m, g_ml_fid)
    let exit = mir_add_bb(mut m, g_ml_fid)
    let step = if k == NK_FOR { mir_add_bb(mut m, g_ml_fid) } else { head }
    let res = ml_alloc_slot(mut m, 8, 8)
    ml_store_slot(mut m, res, MT_I64, 0, ml_const_i64(mut m, 0))
    var ctr = -1
    var limit = -1
    var incl = false
    var collection = -1
    var ck = LK_SCALAR
    if k == NK_FOR {
        ctr = ml_alloc_slot(mut m, 8, 8)
        if g_n_kind[it] == NK_RANGE {
            let start = ml_emit_expr(mut m, g_n_i0[it])
            limit = ml_emit_expr(mut m, g_n_i1[it])
            incl = g_n_i2[it] != 0
            ml_store_slot(mut m, ctr, MT_I64, 0, start)
        } else {
            ck = ml_infer_expr_kind(it)
            collection = ml_emit_expr(mut m, it)
            ml_store_slot(mut m, ctr, MT_I64, 0, ml_const_i64(mut m, 0))
            limit = ml_collection_len(mut m, collection, ck)
        }
    }
    ml_emit_jmp(mut m, head)
    ml_switch_bb(head)
    if k == NK_FOR {
        let v = ml_load_slot(mut m, ctr, MT_I64, 0)
        ml_emit_br_icmp(mut m, if incl { CC_SLE } else { CC_SLT }, v, limit, body, exit)
        ml_switch_bb(body)
        if collection < 0 { ml_loc_push(g_n_s0.get(e), ctr, LK_SCALAR, "") }
        else {
            ml_bind_element(mut m, it, collection, ck, v, g_n_s0.get(e))
        }
    } else {
        if k == NK_WHILE { ml_emit_condition(mut m, it, body, exit) }
        else { ml_emit_jmp(mut m, body) }
        ml_switch_bb(body)
    }
    g_ml_loop_cont.push(step)
    g_ml_loop_exit.push(exit)
    g_ml_loop_rslot.push(res)
    g_ml_loop_rmty.push(MT_I64)
    g_ml_loop_broke.push(0)
    g_ml_loop_cont_hit.push(0)
    g_ml_loop_dmark.push(g_ml_drop_kind.len())
    g_ml_loop_defmark.push(g_ml_defer_expr.len())
    let _ = ml_emit_expr(mut m, if k == NK_LOOP { it } else { g_n_i1[e] })
    let _ = g_ml_loop_cont.pop()
    let _ = g_ml_loop_exit.pop()
    let _ = g_ml_loop_rslot.pop()
    let _ = g_ml_loop_rmty.pop()
    let broke = g_ml_loop_broke.pop()
    let continued = g_ml_loop_cont_hit.pop()
    let _ = g_ml_loop_dmark.pop()
    let _ = g_ml_loop_defmark.pop()
    ml_loc_truncate(lm)
    let falls = g_ml_terminated == 0
    ml_emit_jmp(mut m, step)
    if k == NK_FOR && (falls || continued != 0) {
        ml_switch_bb(step)
        let cur = ml_load_slot(mut m, ctr, MT_I64, 0)
        if incl {
            let inc = mir_add_bb(mut m, g_ml_fid)
            ml_emit_br_icmp(mut m, CC_EQ, cur, limit, exit, inc)
            ml_switch_bb(inc)
        }
        let next = ml_emit_arith_op(mut m, BOP_ADD, cur, ml_const_i64(mut m, 1))
        ml_store_slot(mut m, ctr, MT_I64, 0, next)
        ml_emit_jmp(mut m, head)
    }
    if k == NK_LOOP && broke == 0 { return -1 }
    ml_switch_bb(exit)
    ml_load_slot(mut m, res, MT_I64, 0)
}

fn ml_bool_str(mut m: MirMod, v: i64) -> i64 {
    let dst = mir_new_vreg(mut m, MT_PTR)
    let a = ml_const_str(mut m, "true")
    let b = ml_const_str(mut m, "false")
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SELECT, MT_PTR, 0, dst, ml_to_bool(mut m, v), a, b, 0)
    dst
}

fn ml_print(mut m: MirMod, e: i64, name: str) -> i64 {
    let arg = if ast_clen(e) > 0 { g_n_i0[ast_child(e, 0)] } else { -1 }
    let lk = if arg >= 0 { ml_infer_expr_kind(arg) } else { LK_STR }
    let release = lk == LK_OWNED_STR && g_ml_infer_owned != 0
    var v = if arg >= 0 { ml_emit_expr(mut m, arg) } else { ml_const_str(mut m, "") }
    if g_ml_terminated != 0 { return -1 }
    var sym = str.concat("grace_", name)
    if lk_is_str(lk) || lk == LK_BOOL {
        if lk == LK_BOOL { v = ml_bool_str(mut m, v) }
        if str.starts_with(name, "e") { sym = str.concat("grace_io_", name) }
        else { sym = str.concat(sym, "_str") }
    } else if lk == LK_FLOAT { sym = str.concat(sym, "_f64") }
    else { sym = str.concat(sym, "_i64") }
    var args = Vec[i64].with_capacity(1)
    args.push(v)
    let _ = ml_emit_rt_call(mut m, sym, MT_VOID, args)
    if release { let _ = ml_emit_rt_call(mut m, "grace_str_free", MT_VOID, args) }
    ml_const_i64(mut m, 0)
}

fn ml_emit_args(mut m: MirMod, e: i64, sym: str, recv: i64) -> Vec[i64] {
    var args = Vec[i64].with_capacity(ast_clen(e) + 1)
    if recv >= 0 { args.push(recv) }
    var i = 0
    while i < ast_clen(e) && g_ml_terminated == 0 {
        let arg = g_n_i0[ast_child(e, i)]
        args.push(ml_emit_call_arg(mut m, sym, args.len(), arg))
        i += 1
    }
    args
}

// Only call after a consuming operation whose result cannot alias its input.
// A named local is always governed by its lexical drop or by the caller.
pub fn ml_release_text_temp(mut m: MirMod, e: i64, value: i64) {
    if e < 0 || value < 0 || g_ml_terminated != 0 { return }
    let k = g_n_kind[e]
    if k != NK_CALL && k != NK_METHOD_CALL && k != NK_INTERP_STR && k != NK_INDEX && k != NK_BINARY { return }
    if ml_infer_expr_kind(e) != LK_OWNED_STR || g_ml_infer_owned == 0 { return }
    var args = Vec[i64].with_capacity(1)
    args.push(value)
    let _ = ml_emit_rt_call(mut m, "grace_str_free", MT_VOID, args)
}

fn ml_release_text_args(mut m: MirMod, e: i64, args: Vec[i64]) {
    var i = ast_clen(e)
    while i > 0 {
        i -= 1
        ml_release_text_temp(mut m, g_n_i0[ast_child(e, i)], args[i])
    }
}

fn ml_direct(mut m: MirMod, e: i64, sym: str, recv: i64, tail: bool) -> i64 {
    var args = ml_emit_args(mut m, e, sym, recv)
    if g_ml_terminated != 0 { return -1 }
    if args.len() != g_ml_fn_param_count.get_or(sym, -1) {
        return ml_error(mut m, e, str.concat("argument count mismatch in call to ", sym))
    }
    if !tail {
        let f = g_ml_defined_fns.get_or(sym, -1)
        // Emit the hint at its use, even in dev and when called via an
        // import alias. Only the standard module has intrinsic semantics.
        if recv < 0 && f >= 0 && str.eq(g_mod_key.get(g_n_mod[f]), "std.hint") {
            return ml_emit_rt_intrinsic(mut m, str.concat("hint_", g_n_s0.get(f)), args)
        }
        let result = ml_emit_direct_fn_call(mut m, sym, args)
        if recv < 0 && f >= 0 && str.eq(g_mod_key.get(g_n_mod[f]), "std.str") {
            ml_release_text_args(mut m, e, args)
        }
        return result
    }
    let fid = ml_queue_fn(mut m, sym)
    if fid < 0 { return ml_error(mut m, e, "tail call requires a Grace function") }
    var i = 0
    while i < args.len() {
        args[i] = ml_ensure_ty(mut m, args[i], ml_fn_param_mty_at(sym, i))
        i += 1
    }
    ml_emit_defers_from(mut m, g_ml_defer_base, false)
    ml_emit_drops_from(mut m, g_ml_drop_base, "")
    ml_emit_arena_pops(mut m, g_ml_arena_depth)
    if ml_is_pair(g_ml_fn_ret_lk) {
        args.push(m.fn_param_vregs[m.fn_param_vregs_start[g_ml_fid] + m.fn_nparams[g_ml_fid] - 1])
    }
    let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_TAILCALL, MT_VOID, -1, -1, fid, args)
    g_ml_terminated = 1
    -1
}

fn ml_call(mut m: MirMod, e: i64, tail: bool) -> i64 {
    let cal = g_n_i0[e]
    if g_n_kind[cal] == NK_PATH && ml_loc_find(g_n_s0.get(cal)) < 0 {
        let name = g_n_s0.get(cal)
        if str.eq(name, "sizeof") || str.eq(name, "alignof") {
            return ml_const_i64(mut m, ml_eval_sizeof_or_alignof(g_n_i0[ast_child(e, 0)], str.eq(name, "alignof")))
        }
        if str.eq(name, "print") || str.eq(name, "println") || str.eq(name, "eprint") || str.eq(name, "eprintln") {
            return ml_print(mut m, e, name)
        }
        let nid = mod_resolve_local(g_ml_cur_mod, name)
        if nid >= 0 && g_n_kind[nid] == NK_FN {
            let sym = mod_mangle(g_res_mod, g_res_name)
            if g_ml_defined_fns.contains(sym) { return ml_direct(mut m, e, sym, -1, tail) }
        }
        if g_ml_ext_fn_ret_lk.contains(name) { return ml_direct(mut m, e, name, -1, tail) }
        let key = ml_resolve_variant_key(name, name)
        if str.len(key) > 0 { return ml_variant(mut m, key, e) }
        return ml_error(mut m, e, str.concat("unknown function ", name))
    }
    let fnval = if g_n_kind[cal] == NK_CLOSURE {
        ml_emit_closure_val(mut m, cal, 0, 0, true)
    } else { ml_emit_expr(mut m, cal) }
    let args = ml_emit_args(mut m, e, "", -1)
    ml_emit_indirect_call(mut m, fnval, args)
}

fn ml_variant(mut m: MirMod, key: str, args: i64) -> i64 {
    let name = g_ml_enum_names.get(g_ml_var_enum.get_or(key, 0))
    ml_emit_enum_construct(mut m, name, g_ml_var_tag.get_or(key, 0), args)
}

// Use the public declaration for callback types and numeric coercions. The
// implementation may receive an opaque handle or a raw closure pointer, which
// cannot supply these types on its own.
fn ml_ui_method(mut m: MirMod, e: i64, rk: i64, rv: i64) -> i64 {
    if g_link_platform == NATIVE_WEB && rk == LK_UI_APP && str.eq(g_n_s0.get(e), "on_ssr") {
        // Do not construct the callback, including its closure or captures.
        return ml_const_i64(mut m, 0)
    }
    let sym = native_ui_symbol(rk, g_n_s0.get(e))
    let decl = g_ml_ui_methods.get_or(sym, -1)
    if decl < 0 { return ml_error(mut m, e, str.concat("unknown UI method ", g_n_s0.get(e))) }
    let np = ast_clen(decl)
    let instance = np > 0 && g_n_i2[ast_child(decl, 0)] != 0
    let first = if rv < 0 { 0 } else { 1 }
    if instance != (rv >= 0) || np != ast_clen(e) + first {
        return ml_error(mut m, e, str.concat("invalid receiver or argument count for UI method ", g_n_s0.get(e)))
    }
    var args = Vec[i64].with_capacity(np)
    if rv >= 0 { args.push(rv) }
    var i = first
    while i < np {
        let arg = g_n_i0[ast_child(e, i - first)]
        let ty = g_n_i1[ast_child(decl, i)]
        var value = -1
        if ty >= 0 && g_n_kind[ty] == NK_TY_FN && g_n_kind[arg] == NK_CLOSURE {
            let p0 = if ast_clen(ty) > 0 { ml_infer_type_node_kind(ast_child(ty, 0)) } else { LK_SCALAR }
            let p1 = if ast_clen(ty) > 1 { ml_infer_type_node_kind(ast_child(ty, 1)) } else { LK_SCALAR }
            value = ml_emit_closure_val(mut m, arg, p0, p1, false)
        } else {
            value = ml_emit_expr(mut m, arg)
            if g_ml_terminated != 0 { return -1 }
            let expected = ml_infer_type_node_kind(ty)
            if expected == LK_FLOAT {
                value = ml_to_f64_numeric(mut m, value, ml_infer_expr_kind(arg))
            } else if expected == LK_SCALAR && ml_infer_expr_kind(arg) == LK_FLOAT {
                let fp = ml_ensure_ty(mut m, value, MT_F64)
                value = mir_new_vreg(mut m, MT_I64)
                let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_I64, MT_I64, 0, value, fp, -1, -1, 0)
            }
        }
        args.push(value)
        i += 1
    }
    let result_ty = ml_type_node_to_mty(g_n_i1[decl])
    let result = ml_emit_rt_call(mut m, sym, result_ty, args)
    if result_ty == MT_VOID { return ml_const_i64(mut m, 0) }
    result
}

fn ml_method(mut m: MirMod, e: i64, tail: bool) -> i64 {
    let r = g_n_i0[e]
    let method = g_n_s0.get(e)
    let name = g_n_s0.get(r)
    if str.eq(method, "rpc") || str.eq(method, "rpc_with_status") {
        let rpc = mir_rpc_call(mut m, e, str.eq(method, "rpc_with_status"))
        if rpc >= 0 { return rpc }
    }
    if str.eq(method, "byte_at") && g_proved_bounds.contains(ast_span_key(e)) {
        if ast_clen(e) == 1 && lk_is_str(ml_infer_expr_kind(r)) {
            return ml_emit_proved_byte(mut m, r, g_n_i0[ast_child(e, 0)])
        }
        if ast_clen(e) == 2 && g_n_kind[r] == NK_PATH {
            let mid = mod_resolve_alias(g_ml_cur_mod, name)
            if mid >= 0 && str.eq(g_mod_key.get(mid), "std.str") {
                return ml_emit_proved_byte(mut m, g_n_i0[ast_child(e, 0)], g_n_i0[ast_child(e, 1)])
            }
        }
    }
    if g_n_kind[r] == NK_INDEX && g_n_kind[g_n_i0[r]] == NK_PATH && str.eq(g_n_s0.get(g_n_i0[r]), "Vec") {
        let ve = ml_velem_from_ctor_recv(r)
        var args = ml_emit_args(mut m, e, "", -1)
        if str.len(ve) == 0 { return ml_emit_static_stdlib(mut m, "Vec", method, args) }
        if str.eq(method, "new") { return ml_emit_rt_call(mut m, "grace_bytes_new", MT_PTR, args) }
        args.push(ml_const_i64(mut m, ml_velem_size(ve)))
        return ml_emit_rt_call(mut m, str.concat("grace_buf_", method), MT_PTR, args)
    }
    if g_n_kind[r] == NK_PATH && ml_loc_find(name) < 0 {
        if str.eq(name, "task") && str.eq(method, "race") && ast_clen(e) == 2 {
            // The scheduler joins both fibers synchronously. Their captures can
            // therefore live in the caller's frame until the race returns.
            var args = Vec[i64].with_capacity(2)
            var i = 0
            while i < 2 {
                let body = g_n_i0[ast_child(e, i)]
                args.push(ml_emit_closure_val(mut m, body, 0, 0, true))
                i += 1
            }
            return ml_emit_rt_call(mut m, "grace_sim_race2", MT_I64, args)
        }
        if str.eq(name, "__mem") { return ml_emit_mem_intrinsic(mut m, method, e) }
        if str.eq(name, "__sys") { return ml_emit_sys_intrinsic(mut m, method, e) }
        if str.eq(name, "__cpu") { return ml_emit_cpu_intrinsic(mut m, method, e) }
        if str.eq(name, "__atomic") { return ml_emit_atomic_intrinsic(mut m, method, e) }
        let sk = lk_simd_from_name(name)
        if lk_is_simd(sk) {
            if ml_is_pair(sk) { return ml_pair_static(mut m, sk, method, e) }
            return ml_emit_simd_static(mut m, sk, method, e)
        }
        let mid = mod_resolve_alias(g_ml_cur_mod, name)
        if mid >= 0 {
            let sym = mod_mangle(mid, method)
            if g_ml_defined_fns.contains(sym) { return ml_direct(mut m, e, sym, -1, tail) }
        }
        let nid = mod_resolve_local(g_ml_cur_mod, name)
        if nid < 0 || g_n_kind[nid] == NK_STRUCT || g_n_kind[nid] == NK_ENUM {
            var typ = name
            if nid >= 0 {
                typ = g_res_name
                let sym = str.concat(mod_mangle(g_res_mod, typ), str.concat("_", method))
                if g_ml_defined_fns.contains(sym) { return ml_direct(mut m, e, sym, -1, tail) }
                if str.eq(g_mod_key.get(g_res_mod), "std.ui") {
                    return ml_ui_method(mut m, e, lk_from_type_name(typ), -1)
                }
                if g_n_kind[nid] == NK_ENUM {
                    let key = ml_resolve_variant_key(method, str.concat(name, str.concat(".", method)))
                    if str.len(key) > 0 { return ml_variant(mut m, key, e) }
                }
            }
            let args = ml_emit_args(mut m, e, "", -1)
            let result = ml_emit_static_stdlib(mut m, typ, method, args)
            if result >= 0 { return result }
            return ml_error(mut m, e, str.concat("unresolved static method ", str.concat(name, str.concat(".", method))))
        }
    }
    if g_n_kind[r] == NK_FIELD_ACCESS && g_n_kind[g_n_i0[r]] == NK_PATH {
        let mid = mod_resolve_alias(g_ml_cur_mod, g_n_s0.get(g_n_i0[r]))
        if mid >= 0 {
            let typ = mod_mangle(mid, name)
            let sym = str.concat(typ, str.concat("_", method))
            if g_ml_defined_fns.contains(sym) { return ml_direct(mut m, e, sym, -1, tail) }
            let key = str.concat(typ, str.concat(".", method))
            if g_ml_var_tag.contains(key) { return ml_variant(mut m, key, e) }
            let member = mod_resolve_member(mid, name)
            if member >= 0 && g_n_kind[member] == NK_STRUCT {
                if str.eq(g_mod_key.get(mid), "std.ui") {
                    return ml_ui_method(mut m, e, lk_from_type_name(name), -1)
                }
                let args = ml_emit_args(mut m, e, "", -1)
                let v = ml_emit_static_stdlib(mut m, name, method, args)
                if v >= 0 { return v }
            }
        }
    }
    let st = ml_infer_expr_stype(r)
    let rk = ml_infer_expr_kind(r)
    let rv = ml_emit_expr(mut m, r)
    if g_ml_terminated != 0 { return -1 }
    if str.len(st) > 0 {
        let sym = str.concat(st, str.concat("_", method))
        if g_ml_defined_fns.contains(sym) { return ml_direct(mut m, e, sym, rv, tail) }
    }
    if (rk >= LK_UI_APP && rk <= LK_UI_ROUTE_CTX) ||
        (rk == LK_UINODE && g_ml_ui_methods.contains(native_ui_symbol(rk, method))) {
        return ml_ui_method(mut m, e, rk, rv)
    }
    if lk_is_flat_vec(rk) || (lk_is_vec(rk) && str.eq(method, "set_len")) {
        return ml_emit_flat_vec_method(mut m, rv, ml_infer_expr_velem(r), method, e)
    }
    let saved_hint = g_ml_hint_p0
    let saved_st = g_ml_hint_s1
    if rk == LK_HTTP {
        g_ml_hint_p0 = LK_HTTP_REQ
        if str.eq(method, "ws") { g_ml_hint_s1 = mod_mangle(g_mod_by_key.get_or("std.ws", -1), "WsConn") }
        if str.eq(method, "sse") { g_ml_hint_s1 = mod_mangle(g_mod_by_key.get_or("std.sse", -1), "SseWriter") }
        let http = g_mod_by_key.get_or("std.http", -1)
        let sym = mod_mangle(http, str.concat("HttpServer_", method))
        if http >= 0 && g_ml_defined_fns.contains(sym) {
            let value = ml_direct(mut m, e, sym, rv, tail)
            g_ml_hint_p0 = saved_hint
            g_ml_hint_s1 = saved_st
            return value
        }
    }
    let args = ml_emit_args(mut m, e, "", -1)
    g_ml_hint_p0 = saved_hint
    g_ml_hint_s1 = saved_st
    if g_ml_terminated != 0 { return -1 }
    if lk_is_bytes(rk) && (str.starts_with(method, "read_") || str.starts_with(method, "write_")) &&
        (str.ends_with(method, "_le") || str.ends_with(method, "_be")) {
        let width = if str.find(method, "16") >= 0 { 2 } else if str.find(method, "32") >= 0 { 4 } else { 8 }
        let be = str.ends_with(method, "_be")
        let fp = str.find(method, "_f") >= 0
        let proved = g_proved_bounds.contains(ast_span_key(e))
        if proved { g_ml_elided_bounds += 1 }
        if str.starts_with(method, "read_") && args.len() == 1 {
            return ml_emit_bytes_wide_load(mut m, rv, args[0], width, be, str.find(method, "_i") >= 0, fp, proved)
        }
        if str.starts_with(method, "write_") && args.len() == 2 {
            return ml_emit_bytes_wide_store(mut m, rv, args[0], args[1], width, be, fp, proved)
        }
    }
    if lk_is_simd(rk) {
        var kinds = Vec[i64].with_capacity(args.len())
        var i = 0
        while i < args.len() { kinds.push(ml_infer_expr_kind(g_n_i0[ast_child(e, i)])); i += 1 }
        if ml_is_pair(rk) { return ml_pair_method(mut m, rk, rv, method, args, kinds, e) }
        return ml_emit_simd_instance(mut m, rk, rv, method, args, kinds, e)
    }
    let v = ml_emit_instance_stdlib(mut m, rk, rv, method, args)
    if lk_is_str(rk) || rk == LK_SB || rk == LK_STRVEC || lk_is_bytes(rk) {
        ml_release_text_args(mut m, e, args)
    }
    if lk_is_str(rk) { ml_release_text_temp(mut m, r, rv) }
    if v < 0 { return ml_error(mut m, e, str.concat("unresolved method ", str.concat(st, str.concat(".", method)))) }
    v
}

fn ml_emit_symbol(mut m: MirMod, e: i64, sym: str) -> i64 {
    let gid = ml_static_id(mut m, sym)
    if gid >= 0 { return ml_load_slot(mut m, ml_const_global(mut m, gid), g_ml_static_mty.get_or(sym, MT_I64), 0) }
    let si = g_ml_const_str_idx.get_or(sym, -1)
    if si >= 0 { return ml_const_str(mut m, g_ml_const_str_val.get(si)) }
    if g_ml_const_i64.contains(sym) {
        let v = g_ml_const_i64.get_or(sym, 0)
        if ml_infer_expr_kind(e) == LK_FLOAT { return ml_const_f64_bits(mut m, v) }
        return ml_const_i64(mut m, v)
    }
    if g_ml_defined_fns.contains(sym) { return ml_emit_fn_ref_closure(mut m, sym) }
    ml_error(mut m, e, str.concat("unresolved symbol ", sym))
}

fn ml_emit_path(mut m: MirMod, e: i64) -> i64 {
    let name = g_n_s0.get(e)
    let li = ml_loc_find(name)
    if li >= 0 {
        let v = ml_load_slot(mut m, g_ml_loc_slot[li], g_ml_loc_mty[li], g_ml_loc_vsub[li])
        if g_ml_loc_is_ptr[li] != 0 { return ml_load_slot(mut m, v, ml_lk_to_mty(g_ml_loc_kind[li]), g_ml_loc_vsub[li]) }
        return v
    }
    let nid = mod_resolve_local(g_ml_cur_mod, name)
    if nid >= 0 { return ml_emit_symbol(mut m, e, mod_mangle(g_res_mod, g_res_name)) }
    let key = ml_resolve_variant_key(name, name)
    if str.len(key) > 0 { return ml_variant(mut m, key, -1) }
    ml_error(mut m, e, str.concat("unresolved variable ", name))
}

fn ml_read_field(mut m: MirMod, e: i64) -> i64 {
    let b = g_n_i0[e]
    let field = g_n_s0.get(e)
    if g_n_kind[b] == NK_PATH && ml_loc_find(g_n_s0.get(b)) < 0 {
        let name = g_n_s0.get(b)
        let mid = mod_resolve_alias(g_ml_cur_mod, name)
        if mid >= 0 { return ml_emit_symbol(mut m, e, mod_mangle(mid, field)) }
        let nid = mod_resolve_local(g_ml_cur_mod, name)
        if nid >= 0 && g_n_kind[nid] == NK_ENUM {
            let key = ml_resolve_variant_key(field, str.concat(name, str.concat(".", field)))
            if str.len(key) > 0 { return ml_variant(mut m, key, -1) }
        }
    }
    let st = ml_infer_expr_stype(b)
    let ptr = ml_emit_expr(mut m, b)
    if str.len(st) == 0 {
        if str.eq(field, "ns") { return ptr }
        if str.eq(field, "us") { return ml_emit_arith_op(mut m, BOP_MUL, ptr, ml_const_i64(mut m, 1000)) }
        if str.eq(field, "ms") { return ml_emit_arith_op(mut m, BOP_MUL, ptr, ml_const_i64(mut m, 1000000)) }
        if str.eq(field, "s") { return ml_emit_arith_op(mut m, BOP_MUL, ptr, ml_const_i64(mut m, 1000000000)) }
    }
    let key = str.concat(st, str.concat(".", field))
    var off = g_ml_struct_foff.get_or(key, -1)
    if off < 0 {
        let idx = ml_parse_tuple_idx(field)
        if idx >= 0 { off = idx * 8 }
        else { return ml_error(mut m, e, str.concat("unknown field ", key)) }
    }
    ml_emit_field_load(mut m, ptr, off, g_ml_struct_ftag.get_or(key, FT_I64), g_ml_struct_fkind.get_or(key, LK_SCALAR))
}

// Pattern bindings are borrowed locals. Alternatives of one pattern write the
// same slots, but a binding must never overwrite a shadowed outer local.
fn ml_pat_bind_name(mut m: MirMod, name: str, v: i64, lk: i64, tk: str, mark: i64) {
    if mark < 0 || str.len(name) == 0 || str.eq(name, "_") { return }
    let prev = ml_loc_find(name)
    if prev >= mark {
        ml_store_slot(mut m, g_ml_loc_slot[prev], g_ml_loc_mty[prev], g_ml_loc_vsub[prev], v)
        return
    }
    let kind = if lk == LK_OWNED_STR { LK_STR } else { lk }
    let mt = ml_lk_to_mty(kind)
    let sub = ml_lk_to_vsub(kind)
    let slot = ml_value_slot(mut m, mt, sub)
    ml_store_slot(mut m, slot, mt, sub, v)
    ml_loc_push_all(name, slot, kind, mt, sub, "", tk, "", 0)
}

// A tuple declaration is irrefutable. Even an identifier which happens to
// name a module constant declares a fresh local here.
fn ml_bind_pat(mut m: MirMod, pat: i64, v: i64, tk: str) {
    if pat < 0 || g_ml_terminated != 0 { return }
    if g_n_kind[pat] == NK_PAT_IDENT {
        ml_pat_bind_name(mut m, g_n_s0.get(pat), v, LK_SCALAR, tk, g_ml_loc_kind.len())
        return
    }
    if g_n_kind[pat] != NK_PAT_TUPLE { return }
    var i = 0
    while i < ast_clen(pat) {
        let sub = ast_child(pat, i)
        let kind = g_n_kind[sub]
        if kind == NK_PAT_IDENT || kind == NK_PAT_TUPLE {
            let lk = ml_csv_i64_at(tk, i, LK_SCALAR)
            let field = ml_emit_field_load(mut m, v, i * 8, FT_I64, lk)
            if kind == NK_PAT_TUPLE {
                ml_bind_pat(mut m, sub, field, "")
            } else {
                ml_pat_bind_name(mut m, g_n_s0.get(sub), field, lk, "", g_ml_loc_kind.len())
            }
        }
        i += 1
    }
}

fn ml_pat_eq(mut m: MirMod, v: i64, lk: i64, rhs: i64, rk: i64, yes: i64, no: i64) {
    if lk_is_str(lk) || lk_is_str(rk) {
        var args = Vec[i64].with_capacity(2)
        args.push(ml_ensure_ty(mut m, v, MT_PTR))
        args.push(ml_ensure_ty(mut m, rhs, MT_PTR))
        let eq = ml_emit_rt_call(mut m, "grace_str_eq", MT_I64, args)
        ml_emit_br(mut m, eq, yes, no)
    } else if lk == LK_FLOAT || rk == LK_FLOAT {
        let eq = ml_emit_float_cmp(mut m, BOP_EQ, v, lk, rhs, rk)
        ml_emit_br(mut m, eq, yes, no)
    } else {
        let a = ml_ensure_ty(mut m, v, MT_I64)
        let b = ml_ensure_ty(mut m, rhs, MT_I64)
        ml_emit_br_icmp(mut m, CC_EQ, a, b, yes, no)
    }
}

// The variant check dominates all payload loads. Niche enums use zero for
// the empty variant. Other nullary variants have an odd immediate tag.
fn ml_pat_variant(mut m: MirMod, key: str, v: i64, yes: i64, no: i64) -> i64 {
    let tag = g_ml_var_tag.get_or(key, 0)
    let en = g_ml_enum_names.get(g_ml_var_enum.get_or(key, 0))
    let word = ml_ensure_ty(mut m, v, MT_I64)
    if g_ml_enum_niche.get_or(en, 0) != 0 {
        let cc = if tag == 0 { CC_EQ } else { CC_NE }
        ml_emit_br_icmp(mut m, cc, word, ml_const_i64(mut m, 0), yes, no)
        return 0
    }
    if g_ml_var_arity.get_or(key, 0) == 0 {
        ml_emit_br_icmp(mut m, CC_EQ, word, ml_const_i64(mut m, (tag << 1) | 1), yes, no)
        return 0
    }
    let check_tag = mir_add_bb(mut m, g_ml_fid)
    let low = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_AND, MT_I64, 0, low, word, ml_const_i64(mut m, 1), -1, 0)
    ml_emit_br_icmp(mut m, CC_EQ, low, ml_const_i64(mut m, 0), check_tag, no)
    ml_switch_bb(check_tag)
    let actual = ml_emit_field_load(mut m, word, 0, FT_I64, LK_SCALAR)
    ml_emit_br_icmp(mut m, CC_EQ, actual, ml_const_i64(mut m, tag), yes, no)
    8
}

// A negative mark requests a pure boolean test without introducing locals.
// Tuple and enum fields are word-sized, including the bit pattern of a float.
fn ml_pat_test(mut m: MirMod, pat: i64, v: i64, lk: i64, tk: str, yes: i64, no: i64, mark: i64) {
    let pk = g_n_kind[pat]
    let n = ast_clen(pat)
    if pk == NK_PAT_WILD {
        ml_emit_jmp(mut m, yes)
        return
    }
    if pk == NK_PAT_OR {
        var i = 0
        while i < n {
            let next = if i + 1 < n { mir_add_bb(mut m, g_ml_fid) } else { no }
            ml_pat_test(mut m, ast_child(pat, i), v, lk, tk, yes, next, mark)
            if next != no { ml_switch_bb(next) }
            i += 1
        }
        return
    }
    if pk == NK_PAT_RANGE {
        let lo = ml_emit_expr(mut m, g_n_i0[pat])
        let hi = ml_emit_expr(mut m, g_n_i1[pat])
        let word = ml_ensure_ty(mut m, v, MT_I64)
        let upper = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_SGE, word, lo, upper, no)
        ml_switch_bb(upper)
        let cc = if g_n_i2[pat] != 0 { CC_SLE } else { CC_SLT }
        ml_emit_br_icmp(mut m, cc, word, hi, yes, no)
        return
    }
    if pk == NK_PAT_LIT {
        let lit = g_n_i0[pat]
        let rhs = ml_emit_expr(mut m, lit)
        ml_pat_eq(mut m, v, lk, rhs, ml_infer_expr_kind(lit), yes, no)
        return
    }

    var off = 0
    var variant = -1
    if pk == NK_PAT_IDENT || pk == NK_PAT_VARIANT {
        let name = g_n_s0.get(pat)
        let full = if pk == NK_PAT_IDENT { name } else { g_n_s1.get(pat) }
        var sym = ""
        if pk == NK_PAT_IDENT {
            let id = mod_resolve_local(g_ml_cur_mod, name)
            if id >= 0 && g_n_kind[id] == NK_CONST { sym = mod_mangle(g_res_mod, g_res_name) }
        } else {
            sym = ml_resolve_pat_const(full, name)
        }
        if g_ml_const_str_idx.contains(sym) {
            let idx = g_ml_const_str_idx.get_or(sym, 0)
            let rhs = ml_const_str(mut m, g_ml_const_str_val.get(idx))
            ml_pat_eq(mut m, v, lk, rhs, LK_STR, yes, no)
            return
        }
        if g_ml_const_i64.contains(sym) {
            let rhs = ml_const_i64(mut m, g_ml_const_i64.get_or(sym, 0))
            ml_pat_eq(mut m, v, lk, rhs, LK_SCALAR, yes, no)
            return
        }
        let key = ml_resolve_variant_key(name, full)
        if str.len(key) == 0 {
            if pk == NK_PAT_IDENT {
                ml_pat_bind_name(mut m, name, v, lk, tk, mark)
                ml_emit_jmp(mut m, yes)
            } else {
                let _ = ml_error(mut m, pat, str.concat("unknown pattern ", full))
                ml_emit_jmp(mut m, no)
            }
            return
        }
        if n > g_ml_var_arity.get_or(key, 0) {
            let _ = ml_error(mut m, pat, "too many fields in variant pattern")
            ml_emit_jmp(mut m, no)
            return
        }
        let hit = if n == 0 { yes } else { mir_add_bb(mut m, g_ml_fid) }
        off = ml_pat_variant(mut m, key, v, hit, no)
        if n == 0 { return }
        ml_switch_bb(hit)
        let en = mod_resolve_variant_in_mod(g_ml_cur_mod, name)
        if en >= 0 && str.eq(mod_mangle(g_n_mod[en], g_n_s0.get(en)), g_ml_enum_names.get(g_ml_var_enum.get_or(key, 0))) {
            variant = ast_child(en, g_ml_var_tag.get_or(key, 0))
        }
    }
    var i = 0
    while i < n {
        let sub = ast_child(pat, i)
        if g_n_kind[sub] != NK_PAT_WILD {
            var kind = ml_csv_i64_at(tk, i, LK_SCALAR)
            var nested = ""
            if variant >= 0 {
                let ty = g_n_i0[ast_child(variant, i)]
                kind = ml_infer_type_node_kind(ty)
                nested = ml_encode_tuple_type_kinds(ty)
            }
            let field = ml_emit_field_load(mut m, v, off + i * 8, FT_I64, kind)
            let next = if i + 1 == n { yes } else { mir_add_bb(mut m, g_ml_fid) }
            ml_pat_test(mut m, sub, field, kind, nested, next, no, mark)
            if next == yes { return }
            ml_switch_bb(next)
        }
        i += 1
    }
    ml_emit_jmp(mut m, yes)
}

// Enter the true block with bindings visible. The enclosing if/while restores
// its mark before lowering the other branch. A conjunction also exposes
// bindings from the left operand while evaluating the right operand.
fn ml_emit_condition(mut m: MirMod, cond: i64, yes: i64, no: i64) {
    if g_n_kind[cond] == NK_BINARY && g_n_i0[cond] == BOP_AND {
        let rhs = mir_add_bb(mut m, g_ml_fid)
        ml_emit_condition(mut m, g_n_i1[cond], rhs, no)
        if g_ml_terminated == 0 { ml_emit_condition(mut m, g_n_i2[cond], yes, no) }
        return
    }
    if g_n_kind[cond] == NK_IS {
        let scr = g_n_i0[cond]
        let lk = ml_infer_expr_kind(scr)
        let tk = ml_infer_expr_tkinds(scr)
        let v = ml_emit_expr(mut m, scr)
        if g_ml_terminated != 0 { return }
        ml_pat_test(mut m, g_n_i1[cond], v, lk, tk, yes, no, g_ml_loc_kind.len())
    } else {
        let v = ml_emit_expr(mut m, cond)
        if g_ml_terminated != 0 { return }
        ml_emit_br(mut m, v, yes, no)
    }
    ml_switch_bb(yes)
}

fn ml_emit_match(mut m: MirMod, e: i64) -> i64 {
    let scr = g_n_i0[e]
    let lk = ml_infer_expr_kind(scr)
    let owned = g_ml_infer_owned != 0 && lk == LK_OWNED_STR
    let tk = ml_infer_expr_tkinds(scr)
    let v = ml_emit_expr(mut m, scr)
    if g_ml_terminated != 0 { return -1 }
    let kind = ml_infer_expr_kind(e)
    let mt = ml_lk_to_mty(kind)
    let sub = ml_lk_to_vsub(kind)
    let slot = ml_value_slot(mut m, mt, sub)
    let done = mir_add_bb(mut m, g_ml_fid)
    let mark = g_ml_loc_kind.len()
    var i = 0
    while i < ast_clen(e) {
        let arm = ast_child(e, i)
        let guard = g_n_i1[arm]
        let hit = mir_add_bb(mut m, g_ml_fid)
        let next = mir_add_bb(mut m, g_ml_fid)
        ml_pat_test(mut m, g_n_i0[arm], v, lk, tk, hit, next, mark)
        ml_switch_bb(hit)
        if guard >= 0 {
            let body = mir_add_bb(mut m, g_ml_fid)
            ml_emit_condition(mut m, guard, body, next)
        }
        if g_ml_terminated == 0 {
            let value = ml_emit_expr(mut m, g_n_i2[arm])
            ml_store_slot(mut m, slot, mt, sub, value)
            ml_emit_jmp(mut m, done)
        }
        ml_loc_truncate(mark)
        ml_switch_bb(next)
        i += 1
    }
    // Match expressions without a matching arm evaluate to zero.
    ml_store_slot(mut m, slot, mt, sub, ml_zero_val(mut m, mt, sub))
    ml_emit_jmp(mut m, done)
    ml_switch_bb(done)
    if owned {
        var args = Vec[i64].with_capacity(1)
        args.push(v)
        let _ = ml_emit_rt_call(mut m, "grace_str_free", MT_VOID, args)
    }
    ml_load_slot(mut m, slot, mt, sub)
}

fn ml_emit_catch(mut m: MirMod, e: i64) -> i64 {
    let handler_bb = mir_add_bb(mut m, g_ml_fid)
    let err = ml_alloc_typed_slot(mut m, MT_I64)
    g_ml_catch_bb.push(handler_bb)
    g_ml_catch_eslot.push(err)
    g_ml_catch_dmark.push(g_ml_drop_kind.len())
    g_ml_catch_defmark.push(g_ml_defer_expr.len())
    g_ml_catch_type.push(ML_NO_THROW)
    let value = ml_emit_expr(mut m, g_n_i0[e])
    // Restore the enclosing handler before lowering a possible rethrow.
    let err_type = g_ml_catch_type.pop()
    let _ = g_ml_catch_defmark.pop()
    let _ = g_ml_catch_dmark.pop()
    let _ = g_ml_catch_eslot.pop()
    let _ = g_ml_catch_bb.pop()
    if err_type == ML_NO_THROW {
        mir_mark_bb_dead(mut m, handler_bb)
        return value
    }
    let success = g_ml_terminated == 0
    let kind = ml_infer_expr_kind(e)
    let mt = ml_lk_to_mty(kind)
    let sub = ml_lk_to_vsub(kind)
    var slot = -1
    var done = -1
    if success {
        slot = ml_value_slot(mut m, mt, sub)
        done = mir_add_bb(mut m, g_ml_fid)
        ml_store_slot(mut m, slot, mt, sub, value)
        ml_emit_jmp(mut m, done)
    }
    ml_switch_bb(handler_bb)
    let mark = g_ml_loc_kind.len()
    let name = g_n_s0.get(e)
    if str.len(name) > 0 && !str.eq(name, "_") {
        let mid = if err_type >= 0 { g_n_mod[err_type] } else { g_ml_cur_mod }
        let kind = ml_infer_type_node_kind(err_type)
        let st = ml_resolve_type_struct_in(err_type, mid)
        ml_loc_push(name, err, kind, st)
    }
    let fallback = ml_emit_expr(mut m, g_n_i1[e])
    ml_loc_truncate(mark)
    if !success { return fallback }
    ml_store_slot(mut m, slot, mt, sub, fallback)
    ml_emit_jmp(mut m, done)
    ml_switch_bb(done)
    ml_load_slot(mut m, slot, mt, sub)
}

fn ml_emit_with(mut m: MirMod, e: i64) -> i64 {
    let depth = g_ml_arena_depth
    var sim = 0
    var i = 0
    while i < ast_clen(e) && g_ml_terminated == 0 {
        let h = ast_child(e, i)
        let r = g_n_i0[h]
        if g_n_kind[h] == NK_METHOD_CALL && r >= 0 && g_n_kind[r] == NK_PATH {
            let name = g_n_s0.get(r)
            if str.eq(name, "Arena") {
                let _ = ml_emit_rt_call(mut m, "grace_arena_push", MT_VOID, Vec[i64].new())
                g_ml_arena_depth += 1
            } else if str.eq(name, "sim") || (str.eq(name, "task") && str.eq(g_n_s0.get(h), "deterministic")) {
                let seed = if ast_clen(h) > 0 { ml_emit_expr(mut m, g_n_i0[ast_child(h, 0)]) } else { ml_const_i64(mut m, 0) }
                if g_ml_terminated == 0 {
                    var args = Vec[i64].with_capacity(1)
                    args.push(seed)
                    let _ = ml_emit_rt_call(mut m, "grace_sim_enter", MT_VOID, args)
                    sim += 1
                }
            }
        }
        i += 1
    }
    let v = ml_emit_expr(mut m, g_n_i0[e])
    ml_emit_arena_pops(mut m, g_ml_arena_depth - depth)
    g_ml_arena_depth = depth
    while sim > 0 && g_ml_terminated == 0 {
        let _ = ml_emit_rt_call(mut m, "grace_sim_leave", MT_VOID, Vec[i64].new())
        sim -= 1
    }
    v
}

fn ml_emit_pattern_expr(mut m: MirMod, e: i64) -> i64 {
    let k = g_n_kind[e]
    if k == NK_MATCH { return ml_emit_match(mut m, e) }
    if k == NK_CATCH { return ml_emit_catch(mut m, e) }
    if k == NK_WITH { return ml_emit_with(mut m, e) }
    if k == NK_HANDLE { return ml_emit_expr(mut m, g_n_i0[e]) }
    let mark = g_ml_loc_kind.len()
    let yes = mir_add_bb(mut m, g_ml_fid)
    let no = mir_add_bb(mut m, g_ml_fid)
    let done = mir_add_bb(mut m, g_ml_fid)
    let slot = ml_alloc_typed_slot(mut m, MT_BOOL)
    ml_emit_condition(mut m, e, yes, no)
    ml_loc_truncate(mark)
    if g_ml_terminated != 0 { return -1 }
    ml_store_slot(mut m, slot, MT_BOOL, 0, ml_const_bool(mut m, 1))
    ml_emit_jmp(mut m, done)
    ml_switch_bb(no)
    ml_store_slot(mut m, slot, MT_BOOL, 0, ml_const_bool(mut m, 0))
    ml_emit_jmp(mut m, done)
    ml_switch_bb(done)
    ml_load_slot(mut m, slot, MT_BOOL, 0)
}

fn ml_short_circuit(mut m: MirMod, op: i64, l: i64, lk: i64, rhs: i64) -> i64 {
    let fb = mir_add_bb(mut m, g_ml_fid)
    let end = mir_add_bb(mut m, g_ml_fid)
    let mt = if op == BOP_COALESCE { m.vreg_ty[l] } else { MT_BOOL }
    let slot = ml_alloc_typed_slot(mut m, mt)
    ml_store_slot(mut m, slot, mt, 0, l)
    if op == BOP_COALESCE && lk_is_str(lk) {
        let probe = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br(mut m, l, probe, fb)
        ml_switch_bb(probe)
        ml_emit_br(mut m, ml_emit_field_load(mut m, l, 0, FT_U8, LK_SCALAR), end, fb)
    } else { ml_emit_br(mut m, l, end, fb) }
    ml_switch_bb(fb)
    let r = ml_emit_expr(mut m, rhs)
    ml_store_slot(mut m, slot, mt, 0, r)
    ml_emit_jmp(mut m, end)
    ml_switch_bb(end)
    ml_load_slot(mut m, slot, mt, 0)
}

fn ml_bin_value(mut m: MirMod, e: i64, op: i64, lhs: i64, lk: i64, rhs: i64, rk: i64) -> i64 {
    let cmp = op >= BOP_EQ && op <= BOP_GE
    if op == BOP_ADD && lk_is_str(lk) != lk_is_str(rk) {
        return ml_error(mut m, e, "string addition requires two string operands")
    }
    if lk_is_simd(lk) || lk_is_simd(rk) {
        let sk = if lk_is_simd(lk) { lk } else { rk }
        let l = if lk_is_simd(lk) { lhs } else { ml_emit_simd_splat(mut m, sk, lhs) }
        let r = if lk_is_simd(rk) { rhs } else { ml_emit_simd_splat(mut m, sk, rhs) }
        var mop = "add"
        if op == BOP_SUB { mop = "sub" }
        else if op == BOP_MUL { mop = "mul" }
        else if op == BOP_DIV { mop = "div" }
        else if op == BOP_BITAND { mop = "and" }
        else if op == BOP_BITOR { mop = "or" }
        else if op == BOP_BITXOR { mop = "xor" }
        else if op == BOP_SHL { mop = "shl" }
        else if op == BOP_SHR { mop = "shr" }
        else if op == BOP_EQ { mop = "eq" }
        else if op == BOP_NE { mop = "ne" }
        else if op == BOP_LT { mop = "lt" }
        else if op == BOP_LE { mop = "le" }
        else if op == BOP_GT { mop = "gt" }
        else if op == BOP_GE { mop = "ge" }
        else if op != BOP_ADD { return ml_error(mut m, e, "unsupported SIMD operation") }
        return ml_emit_simd_binary(mut m, sk, mop, l, r)
    }
    if lk == LK_FLOAT || rk == LK_FLOAT {
        if cmp { return ml_emit_float_cmp(mut m, op, lhs, lk, rhs, rk) }
        if op <= BOP_DIV { return ml_emit_float_arith(mut m, op, lhs, lk, rhs, rk) }
    }
    var a = lhs
    var b = rhs
    if lk_is_str(lk) && lk_is_str(rk) {
        var args = Vec[i64].with_capacity(2)
        args.push(lhs)
        args.push(rhs)
        if op == BOP_ADD { return ml_emit_rt_call(mut m, "grace_str_concat", MT_PTR, args) }
        if cmp {
            a = ml_emit_rt_call(mut m, "grace_str_cmp", MT_I64, args)
            b = ml_const_i64(mut m, 0)
        }
    }
    if !cmp { return ml_emit_compound_op(mut m, op + 1, a, b, ast_span_key(e)) }
    var cc = CC_EQ
    if op == BOP_NE { cc = CC_NE }
    else if op == BOP_LT { cc = CC_SLT }
    else if op == BOP_LE { cc = CC_SLE }
    else if op == BOP_GT { cc = CC_SGT }
    else if op == BOP_GE { cc = CC_SGE }
    let v = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, cc, v, a, b, -1, 0)
    v
}

fn ml_emit_proved_byte(mut m: MirMod, base: i64, idx: i64) -> i64 {
    let bv = ml_emit_expr(mut m, base)
    let iv = ml_emit_expr(mut m, idx)
    let dst = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD_IDX, MT_I64, MW_U8, dst, bv, iv, 1, 0)
    g_ml_elided_bounds += 1
    dst
}

fn ml_indexed(mut m: MirMod, e: i64, aop: i64, val: i64, rk: i64) -> i64 {
    let base = g_n_i0[e]
    let idx = g_n_i1[e]
    let bk = ml_infer_expr_kind(base)
    if lk_is_str(bk) && aop == 0 && g_proved_bounds.contains(ast_span_key(e)) {
        return ml_emit_proved_byte(mut m, base, idx)
    }
    if bk == LK_HASHMAP || bk == LK_STRMAP || bk == LK_DICT || bk == LK_STRVEC || lk_is_str(bk) {
        var args = Vec[i64].with_capacity(3)
        args.push(ml_emit_expr(mut m, base))
        args.push(ml_emit_expr(mut m, idx))
        let map = bk == LK_HASHMAP || bk == LK_STRMAP
        var get = "grace_str_byte_at"
        var set = "grace_strvec_set"
        if bk == LK_HASHMAP { get = "grace_map_get_or"; set = "grace_map_insert" }
        if bk == LK_STRMAP { get = "grace_strmap_get_or"; set = "grace_strmap_insert" }
        if bk == LK_STRVEC { get = "grace_strvec_get" }
        if bk == LK_DICT { get = "grace_dict_get"; set = "grace_dict_set" }
        let concat = aop == AOP_ADD && (bk == LK_STRVEC || bk == LK_DICT) && lk_is_str(rk)
        var fv = val
        if aop != AOP_ASSIGN {
            if map { args.push(ml_const_i64(mut m, 0)) }
            let lk = if bk == LK_STRVEC || bk == LK_DICT { LK_STR } else { LK_SCALAR }
            let cur = ml_emit_rt_call(mut m, get, ml_lk_to_mty(lk), args)
            if aop == 0 { return cur }
            if map { let _ = args.pop() }
            fv = ml_bin_value(mut m, e, aop - 1, cur, lk, val, rk)
            // The text getters return a copy and the setters copy their input.
            if concat { ml_emit_drop_ptr_val(mut m, cur, "grace_str_free", "") }
        }
        args.push(fv)
        let _ = ml_emit_rt_call(mut m, set, MT_VOID, args)
        if concat { ml_emit_drop_ptr_val(mut m, fv, "grace_str_free", "") }
        return ml_const_i64(mut m, 0)
    }
    var tag = if lk_is_bytes(bk) { FT_U8 } else { FT_I64 }
    var lk = LK_SCALAR
    var addr = -1
    if lk_is_flat_vec(bk) {
        let ve = ml_infer_expr_velem(base)
        let size = ml_velem_size(ve)
        addr = ml_emit_flat_vec_elem_ptr(mut m, e, base, idx, size)
        if ml_velem_is_struct(ve) {
            if aop == 0 { return addr }
            let n = ml_const_i64(mut m, size)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_MEMCPY, MT_VOID, 0, -1, addr, val, n, 0)
            return ml_const_i64(mut m, 0)
        }
        tag = ml_velem_ftag(ve)
        lk = ml_velem_elem_lk(ve)
    } else { addr = ml_emit_index_addr(mut m, e, base, idx) }
    var fv = val
    if aop != AOP_ASSIGN {
        let cur = ml_emit_field_load(mut m, addr, 0, tag, lk)
        if aop == 0 { return cur }
        fv = ml_bin_value(mut m, e, aop - 1, cur, lk, val, rk)
    }
    ml_emit_field_store(mut m, addr, 0, tag, fv)
    ml_const_i64(mut m, 0)
}

fn ml_assign(mut m: MirMod, e: i64) -> i64 {
    let op = g_n_i0[e]
    let target = g_n_i1[e]
    let rhs = g_n_i2[e]
    let rk = ml_infer_expr_kind(rhs)
    var val = ml_emit_expr(mut m, rhs)
    if g_ml_terminated != 0 { return -1 }
    if g_n_kind[target] == NK_INDEX {
        let result = ml_indexed(mut m, target, op, val, rk)
        if op == AOP_ADD && lk_is_str(rk) && lk_is_str(ml_infer_expr_kind(target)) {
            ml_release_text_temp(mut m, rhs, val)
        }
        return result
    }
    let lk = ml_infer_expr_kind(target)
    let ptr = ml_emit_place_addr(mut m, target)
    if ptr < 0 { return ml_error(mut m, e, "assignment requires an addressable target") }
    let mt = ml_lk_to_mty(lk)
    let sub = ml_lk_to_vsub(lk)
    var tag = -1
    if g_n_kind[target] == NK_FIELD_ACCESS {
        let st = ml_infer_expr_stype(g_n_i0[target])
        let key = str.concat(st, str.concat(".", g_n_s0.get(target)))
        tag = g_ml_struct_ftag.get_or(key, -1)
    }
    if op != AOP_ASSIGN {
        let cur = if tag < 0 { ml_load_slot(mut m, ptr, mt, sub) } else { ml_emit_field_load(mut m, ptr, 0, tag, lk) }
        let input = val
        val = ml_bin_value(mut m, e, op - 1, cur, lk, val, rk)
        if op == AOP_ADD && lk_is_str(lk) && lk_is_str(rk) { ml_release_text_temp(mut m, rhs, input) }
    }
    if tag < 0 { ml_store_slot(mut m, ptr, mt, sub, val) }
    else { ml_emit_field_store(mut m, ptr, 0, tag, val) }
    ml_const_i64(mut m, 0)
}

fn ml_aggregate(mut m: MirMod, e: i64) -> i64 {
    let tuple = g_n_kind[e] == NK_TUPLE
    let st = if tuple { "" } else { ml_resolve_struct_lit_name(e) }
    let size = g_ml_struct_size.get_or(st, ast_clen(e) * 8)
    var ptr = -1
    if str.len(ml_struct_drop_sym(st)) > 0 {
        var args = Vec[i64].with_capacity(1)
        args.push(ml_const_i64(mut m, size))
        ptr = ml_emit_rt_call(mut m, "grace_alloc", MT_PTR, args)
    } else { ptr = ml_emit_alloc_struct(mut m, size) }
    var i = 0
    while i < ast_clen(e) {
        let item = ast_child(e, i)
        let expr = if tuple { item } else { g_n_i0[item] }
        let v = ml_emit_expr(mut m, expr)
        if g_ml_terminated != 0 { return -1 }
        let key = str.concat(st, str.concat(".", g_n_s0.get(item)))
        let off = g_ml_struct_foff.get_or(key, i * 8)
        ml_emit_field_store(mut m, ptr, off, g_ml_struct_ftag.get_or(key, FT_I64), v)
        i += 1
    }
    ptr
}

fn ml_sequence(mut m: MirMod, e: i64) -> i64 {
    let interp = g_n_kind[e] == NK_INTERP_STR
    let bytes = g_n_kind[e] == NK_LIT_BSTR
    let strings = !interp && !bytes && ml_array_lit_is_str(e)
    let n = if bytes { str.len(g_n_s0.get(e)) } else { ast_clen(e) }
    let ctor = if interp { "grace_sb_with_capacity" } else if strings { "grace_strvec_with_capacity" } else { "grace_vec_with_capacity" }
    var args = Vec[i64].with_capacity(2)
    args.push(ml_const_i64(mut m, n))
    let ptr = ml_emit_rt_call(mut m, ctor, MT_PTR, args)
    args[0] = ptr
    var i = 0
    while i < n {
        let arg = if bytes { -1 } else { ast_child(e, i) }
        let lk = ml_infer_expr_kind(arg)
        var val = if bytes { ml_const_i64(mut m, str.byte_at(g_n_s0.get(e), i)) } else { ml_emit_expr(mut m, arg) }
        var push = if strings { "grace_strvec_push" } else { "grace_vec_push" }
        if interp {
            if lk == LK_BOOL { val = ml_bool_str(mut m, val) }
            if lk_is_str(lk) || lk == LK_BOOL { push = "grace_sb_push_str" }
            else if lk == LK_FLOAT { push = "grace_sb_push_f64" }
            else { push = "grace_sb_push_i64" }
        }
        args.push(val)
        let _ = ml_emit_rt_call(mut m, push, MT_VOID, args)
        if lk_is_str(lk) && (strings || interp) { ml_release_text_temp(mut m, arg, val) }
        let _ = args.pop()
        i += 1
    }
    if !interp { return ptr }
    let out = ml_emit_rt_call(mut m, "grace_sb_finish", MT_PTR, args)
    let _ = ml_emit_rt_call(mut m, "grace_sb_free", MT_VOID, args)
    out
}

pub fn ml_emit_expr(mut m: MirMod, e: i64) -> i64 {
    if g_ml_terminated != 0 { return -1 }
    if e < 0 { return ml_const_i64(mut m, 0) }
    let k = g_n_kind[e]
    let a = g_n_i0[e]
    let b = g_n_i1[e]
    if k == NK_LIT_INT || k == NK_LIT_CHAR || k == NK_LIT_BYTE { return ml_const_i64(mut m, a) }
    if k == NK_LIT_BOOL { return ml_const_bool(mut m, a) }
    if k == NK_LIT_FLOAT { return ml_const_f64_bits(mut m, a) }
    if k == NK_LIT_STR || k == NK_LIT_CSTR || k == NK_LIT_TAGSTR { return ml_const_str(mut m, g_n_s0.get(e)) }
    if k == NK_INTERP_STR || k == NK_ARRAY_LIT || k == NK_LIT_BSTR { return ml_sequence(mut m, e) }
    if k == NK_PATH { return ml_emit_path(mut m, e) }
    if k == NK_BLOCK { return ml_emit_block(mut m, e, false) }
    if k == NK_IF { return ml_emit_if(mut m, e, false) }
    if k == NK_WHILE || k == NK_FOR || k == NK_LOOP { return ml_emit_loop(mut m, e) }
    if k == NK_IS || k == NK_MATCH || k == NK_CATCH || k == NK_WITH || k == NK_HANDLE {
        return ml_emit_pattern_expr(mut m, e)
    }
    if k == NK_TRY || k == NK_COMPTIME { return ml_emit_expr(mut m, a) }
    if k == NK_STRUCT_LIT || k == NK_TUPLE { return ml_aggregate(mut m, e) }
    if k == NK_CALL { return ml_call(mut m, e, false) }
    if k == NK_METHOD_CALL { return ml_method(mut m, e, false) }
    if k == NK_FIELD_ACCESS { return ml_read_field(mut m, e) }
    if k == NK_CLOSURE { return ml_emit_closure_val(mut m, e, g_ml_hint_p0, g_ml_hint_p1, false) }
    if k == NK_INDEX { return ml_indexed(mut m, e, 0, -1, LK_SCALAR) }
    if k == NK_ASSIGN { return ml_assign(mut m, e) }
    if k == NK_VIEW {
        if a == VIEW_UI { return ml_emit_ui_view(mut m, e) }
        return ml_emit_html_view(mut m, e)
    }
    if k == NK_UNARY {
        let v = ml_emit_expr(mut m, b)
        if g_ml_terminated != 0 { return -1 }
        if a == UOP_TAKE || a == UOP_MUT { return v }
        let lk = ml_infer_expr_kind(b)
        if a == UOP_BITNOT && lk_is_simd(lk) { return ml_emit_simd_unary_not(mut m, lk, v) }
        if a == UOP_NOT {
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, v, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        if a == UOP_NEG && lk != LK_FLOAT { return ml_emit_arith_op(mut m, BOP_SUB, ml_const_i64(mut m, 0), v) }
        let mt = if a == UOP_NEG { MT_F64 } else { MT_I64 }
        let op = if a == UOP_NEG { MOP_FNEG } else { MOP_NOT }
        let r = mir_new_vreg(mut m, mt)
        let _ = mir_emit(mut m, g_ml_cur_bb, op, mt, 0, r, ml_ensure_ty(mut m, v, mt), -1, -1, 0)
        return r
    }
    if k == NK_BINARY {
        // Bindings introduced by an is-pattern are visible throughout the
        // true path of &&, including when the result is used as a value.
        if a == BOP_AND { return ml_emit_pattern_expr(mut m, e) }
        let lhs = ml_emit_expr(mut m, b)
        if g_ml_terminated != 0 { return -1 }
        let lk = ml_infer_expr_kind(b)
        let right = g_n_i2[e]
        if a == BOP_OR || a == BOP_COALESCE { return ml_short_circuit(mut m, a, lhs, lk, right) }
        let rhs = ml_emit_expr(mut m, right)
        if g_ml_terminated != 0 { return -1 }
        let rk = ml_infer_expr_kind(right)
        let result = ml_bin_value(mut m, e, a, lhs, lk, rhs, rk)
        if lk_is_str(lk) && lk_is_str(rk) {
            ml_release_text_temp(mut m, right, rhs)
            ml_release_text_temp(mut m, b, lhs)
        }
        return result
    }
    if k == NK_CAST {
        let v = ml_emit_expr(mut m, a)
        let lk = ml_infer_expr_kind(a)
        let dk = ml_infer_type_node_kind(b)
        if dk == LK_FLOAT { return ml_to_f64_numeric(mut m, v, lk) }
        if lk == LK_FLOAT {
            let dst = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_I64, MT_I64, 0, dst, ml_ensure_ty(mut m, v, MT_F64), -1, -1, 0)
            return dst
        }
        return ml_ensure_ty(mut m, v, ml_lk_to_mty(dk))
    }
    if k == NK_BREAK || k == NK_CONTINUE {
        let top = g_ml_loop_cont.len() - 1
        if top < 0 { return ml_error(mut m, e, "loop exit without loop") }
        if k == NK_BREAK {
            let v = ml_emit_expr(mut m, a)
            ml_store_slot(mut m, g_ml_loop_rslot[top], g_ml_loop_rmty[top], 0, v)
            g_ml_loop_broke[top] = 1
        } else { g_ml_loop_cont_hit[top] = 1 }
        ml_emit_defers_from(mut m, g_ml_loop_defmark[top], false)
        ml_emit_drops_from(mut m, g_ml_loop_dmark[top], "")
        ml_emit_jmp(mut m, if k == NK_BREAK { g_ml_loop_exit[top] } else { g_ml_loop_cont[top] })
        return -1
    }
    if k == NK_BECOME {
        if g_n_kind[a] == NK_CALL { return ml_call(mut m, a, true) }
        if g_n_kind[a] == NK_METHOD_CALL { return ml_method(mut m, a, true) }
        return ml_error(mut m, e, "expected call in become")
    }
    if k == NK_RETURN || k == NK_THROW {
        let v = if k == NK_RETURN && g_ml_fn_ret_is_ref_cur != 0 { ml_emit_ref_expr(mut m, a) } else { ml_emit_expr(mut m, a) }
        if k == NK_THROW {
            let f = g_ml_defined_fns.get_or(g_ml_fn_name, -1)
            let err_type = if f >= 0 && g_n_kind[f] == NK_FN { g_n_i3[f] } else { -1 }
            ml_emit_throw_val(mut m, v, err_type)
            return -1
        }
        let skip = if a >= 0 && g_n_kind[a] == NK_PATH { g_n_s0.get(a) } else { "" }
        ml_emit_defers_from(mut m, g_ml_defer_base, false)
        ml_emit_drops_from(mut m, g_ml_drop_base, skip)
        ml_emit_arena_pops(mut m, g_ml_arena_depth)
        ml_emit_ret_ok(mut m, v)
        return -1
    }
    ml_error(mut m, e, str.concat("unsupported expression ", str.from_i64(k)))
}

// A 16 x 32-bit value travels in two AVX2 registers. The in-memory form
// is contiguous, low half first, including for caller-owned return slots.
const ML_PAIR: i64 = -1

fn ml_is_pair(k: i64) -> bool { k == LK_I32X16 || k == LK_F32X16 || k == LK_M32X16 }

fn ml_half_kind(k: i64) -> i64 {
    if k == LK_I32X16 { return LK_I32X8 }
    if k == LK_F32X16 { return LK_F32X8 }
    if k == LK_M32X16 { return LK_M32X8 }
    k
}

fn ml_value_slot(mut m: MirMod, mt: i64, sub: i64) -> i64 {
    if sub == ML_PAIR { return ml_alloc_slot(mut m, 64, 32) }
    ml_alloc_typed_slot(mut m, mt)
}

fn ml_half(mut m: MirMod, ptr: i64, part: i64) -> i64 {
    let v = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VLOAD, MT_V256, VSUB_I32X8, v, ptr, -1, -1, part * 32)
    v
}

fn ml_pair_store(mut m: MirMod, ptr: i64, lo: i64, hi: i64) {
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSTORE, MT_VOID, VSUB_I32X8, -1, ptr, lo, -1, 0)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSTORE, MT_VOID, VSUB_I32X8, -1, ptr, hi, -1, 32)
}

fn ml_pair(mut m: MirMod, lo: i64, hi: i64) -> i64 {
    let slot = ml_alloc_slot(mut m, 64, 32)
    ml_pair_store(mut m, slot, lo, hi)
    slot
}

fn ml_pair_copy(mut m: MirMod, dst: i64, src: i64) {
    let lo = ml_half(mut m, src, 0)
    let hi = ml_half(mut m, src, 1)
    ml_pair_store(mut m, dst, lo, hi)
}

fn ml_pair_static(mut m: MirMod, k: i64, method: str, e: i64) -> i64 {
    if str.eq(method, "zero") || str.eq(method, "splat") {
        let v = ml_emit_simd_static(mut m, ml_half_kind(k), method, e)
        return ml_pair(mut m, v, v)
    }
    if ast_clen(e) != 2 || !str.starts_with(method, "load") {
        return ml_error(mut m, e, str.concat("unsupported SIMD constructor ", method))
    }
    let buf = ml_emit_expr(mut m, g_n_i0[ast_child(e, 0)])
    let idx = ml_emit_expr(mut m, g_n_i0[ast_child(e, 1)])
    let vec = str.eq(method, "load_vec")
    let b8 = str.eq(method, "load_i8") || str.eq(method, "load_u8")
    let b16 = str.eq(method, "load_i16") || str.eq(method, "load_u16")
    let need = if vec || b8 { 16 } else if b16 { 32 } else { 64 }
    ml_emit_span_bounds_check(mut m, buf, idx, need, "SIMD load out of bounds")
    let data = ml_load_slot(mut m, buf, MT_PTR, 0)
    let base = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, base, data, idx, if vec { 4 } else { 1 }, 0)
    if !b8 && !b16 { return ml_pair(mut m, ml_half(mut m, base, 0), ml_half(mut m, base, 1)) }
    let signed = str.eq(method, "load_i8") || str.eq(method, "load_i16")
    let flags = (if signed { 1 } else { 0 }) | (if b16 { 2 } else { 0 })
    let dst = ml_alloc_slot(mut m, 64, 32)
    var part = 0
    while part < 2 {
        let v = mir_new_vreg(mut m, if b8 { MT_I64 } else { MT_V128 })
        if b8 {
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, v, base, -1, -1, part * 8)
        } else {
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VLOAD, MT_V128, VSUB_U8X16, v, base, -1, -1, part * 16)
        }
        let wide = mir_new_vreg(mut m, MT_V256)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VWIDEN, MT_V256, VSUB_I32X8, wide, v, -1, -1, flags)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_VSTORE, MT_VOID, VSUB_I32X8, -1, dst, wide, -1, part * 32)
        part += 1
    }
    dst
}

fn ml_pair_method(mut m: MirMod, k: i64, rv: i64, method: str, av: Vec[i64], ak: Vec[i64], e: i64) -> i64 {
    if str.eq(method, "as_f32x16") { return rv }
    if str.eq(method, "store") || str.eq(method, "store_vec") {
        let vec = str.eq(method, "store_vec")
        ml_emit_span_bounds_check(mut m, av[0], av[1], if vec { 16 } else { 64 }, "SIMD store out of bounds")
        let data = ml_load_slot(mut m, av[0], MT_PTR, 0)
        let dst = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, dst, data, av[1], if vec { 4 } else { 1 }, 0)
        ml_pair_copy(mut m, dst, rv)
        return ml_const_i64(mut m, 0)
    }
    if str.eq(method, "lane") || str.eq(method, "with_lane") {
        let ok = mir_add_bb(mut m, g_ml_fid)
        let bad = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_ULT, av[0], ml_const_i64(mut m, 16), ok, bad)
        ml_switch_bb(bad)
        ml_emit_trap(mut m, "index_oob", "SIMD lane index out of bounds")
        ml_switch_bb(ok)
        var data = rv
        if av.len() == 2 {
            data = ml_alloc_slot(mut m, 64, 32)
            ml_pair_copy(mut m, data, rv)
        }
        let dst = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LEA, MT_PTR, 0, dst, data, av[0], 4, 0)
        let tag = if k == LK_F32X16 { FT_F32 } else { FT_I32 }
        if av.len() == 1 { return ml_emit_field_load(mut m, dst, 0, tag, LK_SCALAR) }
        ml_emit_field_store(mut m, dst, 0, tag, av[1])
        return data
    }
    let hk = ml_half_kind(k)
    let lo = ml_half(mut m, rv, 0)
    let hi = ml_half(mut m, rv, 1)
    if str.starts_with(method, "reduce_") {
        let op = if str.eq(method, "reduce_max") { "max" } else if str.eq(method, "reduce_min") { "min" } else { "add" }
        let joined = ml_emit_simd_binary(mut m, hk, op, lo, hi)
        return ml_emit_simd_instance(mut m, hk, joined, method, av, ak, e)
    }
    if k == LK_M32X16 && av.len() == 0 && !str.eq(method, "not") {
        let a = ml_emit_simd_instance(mut m, hk, lo, "bitmask", av, ak, e)
        let b = ml_emit_simd_instance(mut m, hk, hi, "bitmask", av, ak, e)
        let moved = ml_emit_compound_op(mut m, AOP_SHL, b, ml_const_i64(mut m, 8), 0)
        let mask = ml_emit_compound_op(mut m, AOP_BITOR, a, moved, 0)
        if str.eq(method, "bitmask") { return mask }
        if str.eq(method, "count_ones") {
            let v = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_POPCNT, MT_I64, 0, v, mask, -1, -1, 0)
            return v
        }
        if str.eq(method, "first_set") {
            let idx = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CTZ, MT_I64, 0, idx, mask, -1, -1, 0)
            let out = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SELECT, MT_I64, 0, out, ml_to_bool(mut m, mask), idx, ml_const_i64(mut m, -1), 0)
            return out
        }
        let expected = ml_const_i64(mut m, if str.eq(method, "all") { 65535 } else { 0 })
        let op = if str.eq(method, "any") { BOP_NE } else { BOP_EQ }
        return ml_bin_value(mut m, e, op, mask, LK_SCALAR, expected, LK_SCALAR)
    }
    var name = method
    if str.eq(method, "to_i32x16") { name = "to_i32x8" }
    if str.eq(method, "to_f32x16") { name = "to_f32x8" }
    var al = Vec[i64].with_capacity(av.len())
    var ah = Vec[i64].with_capacity(av.len())
    var kinds = Vec[i64].with_capacity(av.len())
    var i = 0
    while i < av.len() {
        if ml_is_pair(ak[i]) {
            al.push(ml_half(mut m, av[i], 0))
            ah.push(ml_half(mut m, av[i], 1))
        } else { al.push(av[i]); ah.push(av[i]) }
        kinds.push(ml_half_kind(ak[i]))
        i += 1
    }
    let vl = ml_emit_simd_instance(mut m, hk, lo, name, al, kinds, e)
    let vh = ml_emit_simd_instance(mut m, hk, hi, name, ah, kinds, e)
    ml_pair(mut m, vl, vh)
}
