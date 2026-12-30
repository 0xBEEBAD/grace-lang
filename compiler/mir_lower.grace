// Lower the linked Grace AST into the native backend's typed MIR.
// Function signatures and layouts are indexed before lowering. A worklist
// visits only reachable bodies, including generated closures, runtime helpers
// and tests. Entry-block stack slots are promoted by the MIR optimizer.

use std.str
use std.math
use std.bits
use std.collections.{HashMap}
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
// 2. Global Frontend Lowering State Tables (100% Symbol-Driven & Integer-Keyed)
// ===========================================================================

static mut g_ml_inited: i64        = 0
static mut g_ml_syms_inited: i64   = 0
static mut g_ml_checked_arith: i64 = 0
static mut g_ml_elided_bounds: i64 = 0
static mut g_ml_elided_div0: i64   = 0
pub static mut g_ml_cur_mod: i64       = 0
static mut g_ml_helper_id: i64     = 0
static mut g_ml_has_server_fn: i64 = 0

// Pre-interned runtime & method SymIds (populated once per process)
static mut ML_RT_STR_FREE: i64 = 0
static mut ML_RT_STR_DUP: i64 = 0
static mut ML_RT_FREE: i64 = 0
static mut ML_RT_VEC_FREE: i64 = 0
static mut ML_RT_VEC_DROP_BUF: i64 = 0
static mut ML_RT_BYTES_FREE: i64 = 0
static mut ML_RT_BYTES_DROP_BUF: i64 = 0
static mut ML_RT_ARENA_FREE: i64 = 0
static mut ML_RT_MAP_FREE: i64 = 0
static mut ML_RT_SET_FREE: i64 = 0
static mut ML_RT_STRMAP_FREE: i64 = 0
static mut ML_RT_BITSET_FREE: i64 = 0
static mut ML_RT_DEQUE_FREE: i64 = 0
static mut ML_RT_HEAP_FREE: i64 = 0
static mut ML_RT_SB_FREE: i64 = 0
static mut ML_RT_STRVEC_FREE: i64 = 0
static mut ML_RT_HTML_FREE: i64 = 0
static mut ML_RT_UI_FREE: i64 = 0
static mut ML_RT_HTTP_FREE: i64 = 0
static mut ML_RT_JSON_FREE: i64 = 0
static mut ML_RT_RNG_FREE: i64 = 0
static mut ML_RT_ATOMIC_FREE: i64 = 0
static mut ML_RT_MUTEX_FREE: i64 = 0
static mut ML_RT_JB_FREE: i64 = 0
static mut ML_RT_DICT_FREE: i64 = 0
static mut ML_RT_REGEX_FREE: i64 = 0
static mut ML_RT_CLI_FREE: i64 = 0
static mut ML_RT_HTTP_RESP_FREE: i64 = 0
static mut ML_RT_HTTP_CRESP_FREE: i64 = 0
static mut ML_RT_EVLOOP_FREE: i64 = 0
static mut ML_RT_TRAP: i64 = 0
static mut ML_RT_ALLOC_STRUCT_SLOW: i64 = 0
static mut ML_RT_ALLOC: i64 = 0
static mut ML_RT_ARENA_PUSH: i64 = 0
static mut ML_RT_ARENA_POP: i64 = 0
static mut ML_RT_SIM_ENTER: i64 = 0
static mut ML_RT_SIM_LEAVE: i64 = 0
static mut ML_RT_SIM_RACE2: i64 = 0
static mut ML_RT_VEC_GROW: i64 = 0
static mut ML_RT_VEC_POP: i64 = 0
static mut ML_RT_VEC_CLEAR: i64 = 0
static mut ML_RT_BYTES_GROW: i64 = 0
static mut ML_RT_BYTES_NEW: i64 = 0
static mut ML_RT_BYTES_INIT: i64 = 0
static mut ML_RT_BYTES_INIT_CAP: i64 = 0
static mut ML_RT_BYTES_INIT_ZEROED: i64 = 0
static mut ML_RT_VEC_INIT: i64 = 0
static mut ML_RT_VEC_INIT_CAP: i64 = 0
static mut ML_RT_VEC_INIT_ZEROED: i64 = 0
static mut ML_RT_BUF_GROW: i64 = 0
static mut ML_RT_BUF_RESERVE: i64 = 0
static mut ML_RT_BUF_RESIZE_ZEROED: i64 = 0
static mut ML_RT_BUF_INIT_CAP: i64 = 0
static mut ML_RT_BUF_INIT_ZEROED: i64 = 0
static mut ML_RT_STR_LEN: i64 = 0
static mut ML_RT_STR_EQ: i64 = 0
static mut ML_RT_STR_CMP: i64 = 0
static mut ML_RT_STR_CONCAT: i64 = 0
static mut ML_RT_STR_BYTE_AT: i64 = 0
static mut ML_RT_STR_FIND: i64 = 0
static mut ML_RT_STR_FROM_F64: i64 = 0
static mut ML_RT_STR_FROM_U64: i64 = 0
static mut ML_RT_STR_PARSE_I64_OR: i64 = 0
static mut ML_RT_STR_PARSE_U64_OR: i64 = 0
static mut ML_RT_STR_PARSE_F64_OR: i64 = 0
static mut ML_RT_SB_WITH_CAP: i64 = 0
static mut ML_RT_SB_PUSH_STR: i64 = 0
static mut ML_RT_SB_PUSH_I64: i64 = 0
static mut ML_RT_SB_PUSH_U64: i64 = 0
static mut ML_RT_SB_PUSH_F64: i64 = 0
static mut ML_RT_SB_FINISH: i64 = 0
static mut ML_RT_SB_LEN: i64 = 0
static mut ML_RT_SB_CAP: i64 = 0
static mut ML_RT_VEC_WITH_CAP: i64 = 0
static mut ML_RT_VEC_PUSH: i64 = 0
static mut ML_RT_STRVEC_WITH_CAP: i64 = 0
static mut ML_RT_STRVEC_PUSH: i64 = 0
static mut ML_RT_STRVEC_GET: i64 = 0
static mut ML_RT_STRVEC_SET: i64 = 0
static mut ML_RT_STRVEC_LEN: i64 = 0
static mut ML_RT_MAP_GET_OR: i64 = 0
static mut ML_RT_MAP_INSERT: i64 = 0
static mut ML_RT_MAP_LEN: i64 = 0
static mut ML_RT_STRMAP_GET_OR: i64 = 0
static mut ML_RT_STRMAP_INSERT: i64 = 0
static mut ML_RT_DICT_GET: i64 = 0
static mut ML_RT_DICT_SET: i64 = 0
static mut ML_RT_JSON_PARSE_OWNED: i64 = 0
static mut ML_RT_PRINTLN_STR: i64 = 0
static mut ML_RT_RT_INIT: i64 = 0
static mut ML_RT_UI_ELEM: i64 = 0
static mut ML_RT_UI_BEGIN_CHILD: i64 = 0
static mut ML_RT_UI_END_CHILD: i64 = 0
static mut ML_RT_UI_SET_PROP_BOOL: i64 = 0
static mut ML_RT_UI_SET_PROP_STR: i64 = 0
static mut ML_RT_UI_SET_PROP_F64: i64 = 0
static mut ML_RT_UI_SET_PROP_I64: i64 = 0
static mut ML_RT_UI_SET_PROP_FN: i64 = 0
static mut ML_RT_UI_SET_STYLE: i64 = 0
static mut ML_RT_UI_APPEND_CHILD: i64 = 0
static mut ML_RT_UI_APPEND_TEXT: i64 = 0
static mut ML_RT_UI_APPEND_BOOL: i64 = 0
static mut ML_RT_UI_APPEND_I64: i64 = 0
static mut ML_RT_UI_FRAGMENT: i64 = 0
static mut ML_RT_UI_PROP_F64: i64 = 0
static mut ML_RT_HTML_WITH_CAP: i64 = 0
static mut ML_RT_HTML_RAW_LEN: i64 = 0
static mut ML_RT_HTML_RAW: i64 = 0
static mut ML_RT_HTML_TEXT: i64 = 0
static mut ML_RT_HTML_BOOL: i64 = 0
static mut ML_RT_HTML_I64: i64 = 0
static mut ML_RT_HTML_CODE_GRACE: i64 = 0
static mut ML_RT_HTML_FINISH: i64 = 0

// Frequently compared SymIds in mir_lower
static mut MS_U8: i64 = 0
static mut MS_I8: i64 = 0
static mut MS_U16: i64 = 0
static mut MS_I16: i64 = 0
static mut MS_U32: i64 = 0
static mut MS_I32: i64 = 0
static mut MS_U64: i64 = 0
static mut MS_I64: i64 = 0
static mut MS_ISIZE: i64 = 0
static mut MS_USIZE: i64 = 0
static mut MS_CHAR: i64 = 0
static mut MS_F32: i64 = 0
static mut MS_F64: i64 = 0
static mut MS_BOOL: i64 = 0
static mut MS_NAMED: i64 = 0
static mut MS_CAP: i64 = 0
static mut MS_RESERVE: i64 = 0
static mut MS_RESIZE_ZEROED: i64 = 0
static mut MS_PUSH_ZEROED: i64 = 0
static mut MS_PUSH_BYTE: i64 = 0
static mut MS_INSERT: i64 = 0
static mut MS_FROM_STR: i64 = 0
static mut MS_PARSE_I64: i64 = 0
static mut MS_PARSE_I64_OR: i64 = 0
static mut MS_PARSE_U64: i64 = 0
static mut MS_PARSE_U64_OR: i64 = 0
static mut MS_RESULT: i64 = 0
static mut MS_BATCH: i64 = 0
static mut MS_SPAWN: i64 = 0
static mut MS_TP_SUBMIT: i64 = 0
static mut MS_TP_TRY_SUBMIT: i64 = 0
static mut MS_ONCE_CALL: i64 = 0
static mut MS_PURE_STYLE: i64 = 0
static mut MS_MOD_UI_PURE: i64 = 0
static mut MS_MOD_THREAD: i64 = 0
static mut MS_MOD_SYNC_EXT: i64 = 0
static mut MS_TRUE_STR: i64 = 0
static mut MS_FALSE_STR: i64 = 0
static mut MS_HTTP_SERVER: i64 = 0

// Direct-indexed fast tables for built-in type/method SymIds (0..g_ml_fast_sym_lim-1)
static mut g_ml_fast_sym_lim: i64 = 0
static mut g_ml_fast_type_lk: Vec[i64] = 0
static mut g_ml_fast_simd_lk: Vec[i64] = 0
static mut g_ml_fast_ftag: Vec[i64] = 0
static mut g_ml_fast_mth_fl: Vec[i64] = 0

const MF_OWNED_STR_MTH: i64   = 1   // finish, get_str, at_str, get_path, to_str, tag, id, class, text, prop, to_json, to_html, join
const MF_BOOL_MTH: i64        = 2   // is_empty, contains, starts_with, ends_with, has_prop, is_valid, is_match, has_key, has, ok, get_bool, test
const MF_STR_OWNED_MTH: i64   = 4   // trim, to_ascii_lower, to_ascii_upper, to_lower, to_upper, slice, replace, replace_all, repeat, strip_prefix, strip_suffix, pad_left, pad_right
const MF_NLL_SAFE_MOD: i64    = 8   // std.enc, std.crypto, std.crypto_pure, std.hash, std.fs, std.str, std.json, std.json_pure, std.bits, std.io, std.sort
const MF_NLL_BORROW_RECV: i64 = 16  // json, data_ptr, as_ptr, ptr, raw_ptr, as_bytes, as_str, view, iter
const MF_NLL_PRINT_FN: i64    = 32  // println, print, eprintln, eprint, assert
const MF_STR_CMP_MTH: i64     = 64  // eq, cmp, find, rfind, find_from, starts_with, ends_with, count_byte, is_valid_utf8, parse_i64_or
const MF_BYTES_I64_MTH: i64   = 128 // slice_eq, slice_eq_str, eq, slice_hash, slice_parse_i64, find_byte, count_byte

// Module-level symbol & type metadata (100% integer HashMaps keyed by SymId or packed (a<<32)|b)
const CE_ERR: i64   = 0
const CE_INT: i64   = 1
const CE_BOOL: i64  = 2
const CE_FLOAT: i64 = 3
const CE_STR: i64   = 4

static mut g_ce_kind: i64            = 0
static mut g_ce_val: i64             = 0
static mut g_ce_ftag: i64            = 0
static mut g_ce_steps: i64           = 0
static mut g_ce_ret: i64             = 0
static mut g_ce_brk: i64             = 0
static mut g_ce_err_msg: str         = ""
static mut g_ce_var_sym: Vec[i64]    = 0
static mut g_ce_var_kind: Vec[i64]   = 0
static mut g_ce_var_val: Vec[i64]    = 0
static mut g_ce_var_ftag: Vec[i64]   = 0

static mut g_ml_const_i64: HashMap      = 0 // const_sym -> i64 (or bool 0/1 or f64 bits)
static mut g_ml_const_kind: HashMap     = 0 // const_sym -> CE_*
static mut g_ml_const_str_sym: HashMap  = 0 // const_sym -> ast lit node
static mut g_ml_const_str_idx: HashMap  = 0 // const_sym -> index into g_ml_const_str_pool
static mut g_ml_const_str_pool: StrVec  = 0 // evaluated const/static strings
static mut g_ml_const_decl: HashMap     = 0 // const_sym -> NK_CONST ast node
static mut g_ml_const_visiting: HashMap = 0 // const_sym -> 1 (cycle guard)
static mut g_ml_const_list: Vec[i64]    = 0 // NK_CONST nodes deferred until prescan registers fns/structs
static mut g_ml_const_ftag: HashMap     = 0 // const_sym -> FT_*
static mut g_ml_static_kind: HashMap    = 0 // sym -> LK_*
static mut g_ml_static_mty: HashMap     = 0 // sym -> MT_*
static mut g_ml_static_ftag: HashMap    = 0 // sym -> FT_*
static mut g_ml_static_decl: HashMap    = 0 // sym -> ast_node
static mut g_ml_static_stype: HashMap   = 0 // sym -> st_sym
static mut g_ml_static_velem: HashMap   = 0 // sym -> ve_id
static mut g_ml_static_gid: HashMap     = 0 // sym -> MirMod gid

static mut g_ml_ui_methods: HashMap     = 0 // ui_rt_sym -> ast_node
static mut g_ml_ui_owned: HashMap       = 0 // fn_sym -> 1
static mut g_ml_ui_sym_cache: HashMap   = 0 // (rk<<32)|mth_sym -> ui_rt_sym
static mut g_ml_exports: Vec[i64]       = 0 // fn_sym
static mut g_ml_fn_ret_kind: HashMap    = 0 // fn_sym -> LK_*
static mut g_ml_fn_ret_mtys: HashMap    = 0 // fn_sym -> MT_*
static mut g_ml_fn_ret_ftag: HashMap    = 0 // fn_sym -> FT_*
static mut g_ml_fn_ret_stype: HashMap   = 0 // fn_sym -> st_sym
static mut g_ml_fn_ret_tkinds: HashMap  = 0 // fn_sym -> tk_sym
static mut g_ml_fn_ret_velem: HashMap   = 0 // fn_sym -> ve_id
static mut g_ml_fn_pmty_off: HashMap    = 0 // fn_sym -> offset in g_ml_pmty_pool (-1 if none)
static mut g_ml_pmty_pool: Vec[i64]     = 0 // flat pool of param MT_* types
static mut g_ml_fn_param_count: HashMap = 0 // fn_sym -> np
static mut g_ml_fn_ref_mask: HashMap    = 0 // fn_sym -> mask
static mut g_ml_fn_ret_is_ref: HashMap  = 0 // fn_sym -> 1 (scalar ref slot-pointer mode)
static mut g_ml_fn_ret_borrowed: HashMap = 0 // fn_sym -> 1 (any NK_TY_REF return: non-owning)
static mut g_ml_fn_take_mask: HashMap   = 0 // fn_sym -> bitmask of PM_TAKE params
static mut g_ml_fn_take_str_mask: HashMap = 0 // fn_sym -> bitmask of PM_TAKE str params
static mut g_ml_take_self_mths: HashMap = 0 // raw method sym -> 1 if any impl has `take self`
static mut g_ml_struct_is_copy: HashMap = 0 // st_sym -> 1 for `copy struct`
static mut g_ml_fn_thunk_gid: HashMap   = 0 // fn_sym -> gid
static mut g_ml_fn_thunk_fid: HashMap   = 0 // fn_sym -> tfid
static mut g_ml_throwing_fns: HashMap   = 0 // fn_sym -> 1
static mut g_ml_defined_fns: HashMap    = 0 // fn_sym -> ast_node
static mut g_ml_ext_fn_ret_lk: HashMap  = 0 // fn_sym -> LK_*
static mut g_ml_impl_mth: HashMap       = 0 // (st_sym<<32)|mth_sym -> fn_sym
static mut g_ml_struct_drop_fn: HashMap = 0 // st_sym -> drop_fn_sym
static mut g_ml_runtime: HashMap        = 0 // raw_sym -> mangled_fn_sym
static mut g_ml_str_fns: Vec[i64]       = 0 // fn_sym
static mut g_ml_owner: HashMap          = 0 // fn_sym -> owner_st_sym

// Fast per-fid & runtime resolution caches (avoid StrMap/Dict on every call!)
static mut g_ml_sym_to_fid: HashMap     = 0 // fn_sym -> fid
static mut g_ml_rt_resolve_fid: HashMap = 0 // rt_sym -> (fid << 1) | release_struct
static mut g_ml_fid_sym: Vec[i64]       = 0 // fid -> fn_sym
static mut g_ml_fid_ast: Vec[i64]       = 0 // fid -> ast_node (-1 if synthetic)
static mut g_ml_fid_pmty_off: Vec[i64]  = 0 // fid -> offset in g_ml_pmty_pool (-1 if none)
static mut g_ml_fid_pcount: Vec[i64]    = 0 // fid -> declared param count
static mut g_ml_fid_flags: Vec[i64]     = 0 // bit0=throws, bit1=ret_is_ref, bit2=ret_is_pair
static mut g_ml_lit_ro: HashMap         = 0 // ast lit_id/sym_id -> MirMod ro_id
static mut g_ml_inst_rt_cache: HashMap  = 0 // (rk<<32)|mth_sym -> rt_sym_id (0=uncached, -1=none)
static mut g_ml_static_rt_cache: HashMap = 0 // (typ_sym<<32)|mth_sym -> rt_sym_id

// Struct layout tables (keyed by st_sym or (st_sym<<32)|field_sym)
static mut g_ml_struct_fidx: HashMap    = 0
static mut g_ml_struct_foff: HashMap    = 0
static mut g_ml_struct_ftag: HashMap    = 0
static mut g_ml_struct_fkind: HashMap   = 0
static mut g_ml_struct_fstype: HashMap  = 0 // -> field st_sym
static mut g_ml_struct_fvelem: HashMap  = 0 // -> ve_id
static mut g_ml_struct_flen: HashMap    = 0
static mut g_ml_struct_size: HashMap    = 0
static mut g_ml_struct_align: HashMap   = 0

// Enum metadata tables (keyed by en_sym or (en_sym<<32)|var_sym)
static mut g_ml_enum_niche: HashMap     = 0 // en_sym -> 1
static mut g_ml_var_tag: HashMap        = 0 // (en_sym<<32)|v_sym -> tag
static mut g_ml_var_arity: HashMap      = 0 // (en_sym<<32)|v_sym -> arity
static mut g_ml_var_fb_enum: HashMap    = 0 // v_sym -> en_sym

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
static mut g_ml_fn_ret_ftag_cur: i64   = 0
static mut g_ml_fn_ret_is_ref_cur: i64 = 0
static mut g_ml_want_raw_ref: i64      = 0
static mut g_ml_fn_sym: i64            = 0
static mut g_ml_fn_ast: i64            = -1
static mut g_ml_fn_has_ens: i64        = 0
static mut g_ml_in_ens: i64            = 0
static mut g_ml_cur_fn_body: i64       = -1
static mut g_ml_last_block_node: i64   = -1
static mut g_ml_last_block_ftag: i64   = 0
static mut g_ml_fn_has_non_i64_loc: i64 = 0
static mut g_ml_any_non_i64_field: i64 = 0
static mut g_ml_any_int_flat_vec: i64  = 0
static mut g_ml_arena_depth: i64       = 0
static mut g_ml_hint_p0: i64           = 0
static mut g_ml_hint_p1: i64           = 0
static mut g_ml_hint_s1_sym: i64       = 0

// Per-function lexical locals stack (100% flat integer Vecs + O(1) g_ml_sym_to_loc!)
static mut g_ml_sym_to_loc: Vec[i64]   = 0 // sym -> top slot index (-1 if unbound)
static mut g_ml_loc_sym: Vec[i64]      = 0 // local SymId
static mut g_ml_loc_prev: Vec[i64]     = 0 // previous shadowed slot index for g_ml_loc_sym[i]
static mut g_ml_loc_slot: Vec[i64]     = 0 // MOP_ALLOCA vreg
static mut g_ml_loc_kind: Vec[i64]     = 0 // LK_*
static mut g_ml_loc_mty: Vec[i64]      = 0 // MT_*
static mut g_ml_loc_vsub: Vec[i64]     = 0 // VSUB_* (for SIMD)
static mut g_ml_loc_stype: Vec[i64]    = 0 // struct SymId (0 if none)
static mut g_ml_loc_tkinds: Vec[i64]   = 0 // tuple/fn tkinds SymId (0 if none)
static mut g_ml_loc_velem: Vec[i64]    = 0 // ve_id (0=none, 1..10=FT_*, <0=-st_sym)
static mut g_ml_loc_is_ptr: Vec[i64]   = 0 // 1 if slot holds ptr-to-target (ref / mut scalar)
static mut g_ml_loc_ftag: Vec[i64]     = 0 // FT_* integer width/signedness (FT_I64..FT_U64) or FT_F32
static mut g_ml_loc_ref_ty: Vec[i64]   = 0 // NK_TY_REFINED AST node (-1 if unrefined)
static mut g_ml_loc_base: i64          = 0

// Per-function RAII drop stack (pure integer Vecs + cached NLL metadata!)
static mut g_ml_drop_sym: Vec[i64]     = 0
static mut g_ml_drop_kind: Vec[i64]    = 0
static mut g_ml_drop_slot: Vec[i64]    = 0
static mut g_ml_drop_sfn: Vec[i64]     = 0 // struct drop fn SymId (0 if none)
static mut g_ml_drop_lu: Vec[i64]      = 0 // NLL last-use stmt idx (-1 if unknown/untracked)
static mut g_ml_drop_pin: Vec[i64]     = 0 // NLL pinned flag (0 or 1)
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

// Escaped/returned local names (generation-stamped O(1) array, zero StrMap!)
static mut g_ml_ret_gen: Vec[i64]       = 0
static mut g_ml_no_unbox_gen: Vec[i64]  = 0
static mut g_ml_cur_ret_gen: i64        = 1

// Zero-allocation flat-stack NLL state (reused across all blocks!)
static mut g_nll_slot: Vec[i64]         = 0 // sym -> slot in g_nll_sym/lu/pin (-1 outside scan)
static mut g_nll_sym: Vec[i64]          = 0
static mut g_nll_lu: Vec[i64]           = 0
static mut g_nll_pin: Vec[i64]          = 0

// Cached rodata IDs for hot runtime trap messages (avoid StrMap probes per index/arith!)
static mut g_ml_ro_oob_k: i64           = -1
static mut g_ml_ro_oob_m: i64           = -1
static mut g_ml_ro_ovf_k: i64           = -1
static mut g_ml_ro_ovf_m: i64           = -1
static mut g_ml_ro_div_k: i64           = -1
static mut g_ml_ro_div_m: i64           = -1

// Non-reentrant scratch arg vectors & LIFO argument stack (zero heap alloc per call!)
static mut g_ml_coerced_args: Vec[i64]  = 0
static mut g_ml_tmp_args: Vec[i64]      = 0
static mut g_ml_call_args: Vec[i64]     = 0
static mut g_ml_arg_stk: Vec[i64]       = 0
static mut g_ml_phi_bbs: Vec[i64]       = 0
static mut g_ml_phi_vals: Vec[i64]      = 0
static mut g_ml_empty_args: Vec[i64]    = 0

// Auxiliary return channels
static mut g_ml_infer_owned: i64        = 0
static mut g_ml_idx_is_byte: i64        = 0
static mut g_ml_su_kind: i64            = 0
static mut g_ml_su_velem: i64           = 0

pub fn mir_lower_elided_bounds() -> i64 { g_ml_elided_bounds }
pub fn mir_lower_elided_div0() -> i64 { g_ml_elided_div0 }

fn ml_pack2(a: i64, b: i64) -> i64 {
    (a << 32) | (b & 0xFFFFFFFF)
}

fn ml_ensure_sym_arrays() {
    let need = sym_count()
    let cur = g_ml_sym_to_loc.len()
    if cur < need {
        g_ml_sym_to_loc.reserve(need - cur)
        g_ml_ret_gen.reserve(need - cur)
        g_ml_no_unbox_gen.reserve(need - cur)
        g_nll_slot.reserve(need - cur)
        var i: i64 = cur
        while i < need {
            g_ml_sym_to_loc.push(-1)
            g_ml_ret_gen.push(0)
            g_ml_no_unbox_gen.push(0)
            g_nll_slot.push(-1)
            i += 1
        }
    }
}

fn ml_fast_set(mut v: Vec[i64], id: i64, val: i64) {
    while v.len() <= id { v.push(0) }
    v[id] = val
}

fn ml_fast_or(mut v: Vec[i64], id: i64, fl: i64) {
    while v.len() <= id { v.push(0) }
    v[id] = v[id] | fl
}

fn ml_reg_type_lk(name: str, lk: i64) {
    ml_fast_set(mut g_ml_fast_type_lk, sym_intern_str(name), lk)
}

fn ml_reg_simd_lk(name: str, lk: i64) {
    let id = sym_intern_str(name)
    ml_fast_set(mut g_ml_fast_type_lk, id, lk)
    ml_fast_set(mut g_ml_fast_simd_lk, id, lk)
}

fn ml_reg_ftag(name: str, ft: i64) {
    ml_fast_set(mut g_ml_fast_ftag, sym_intern_str(name), ft)
}

fn ml_reg_mfl(name: str, fl: i64) {
    ml_fast_or(mut g_ml_fast_mth_fl, sym_intern_str(name), fl)
}

fn ml_init_syms() {
    if g_ml_syms_inited != 0 { return }
    sym_init()
    ML_RT_STR_FREE = sym_intern_str("grace_str_free")
    ML_RT_STR_DUP = sym_intern_str("grace_str_dup")
    ML_RT_FREE = sym_intern_str("grace_free")
    ML_RT_VEC_FREE = sym_intern_str("grace_vec_free")
    ML_RT_VEC_DROP_BUF = sym_intern_str("grace_vec_drop_buf")
    ML_RT_BYTES_FREE = sym_intern_str("grace_bytes_free")
    ML_RT_BYTES_DROP_BUF = sym_intern_str("grace_bytes_drop_buf")
    ML_RT_ARENA_FREE = sym_intern_str("grace_arena_free")
    ML_RT_MAP_FREE = sym_intern_str("grace_map_free")
    ML_RT_SET_FREE = sym_intern_str("grace_set_free")
    ML_RT_STRMAP_FREE = sym_intern_str("grace_strmap_free")
    ML_RT_BITSET_FREE = sym_intern_str("grace_bitset_free")
    ML_RT_DEQUE_FREE = sym_intern_str("grace_deque_free")
    ML_RT_HEAP_FREE = sym_intern_str("grace_heap_free")
    ML_RT_SB_FREE = sym_intern_str("grace_sb_free")
    ML_RT_STRVEC_FREE = sym_intern_str("grace_strvec_free")
    ML_RT_HTML_FREE = sym_intern_str("grace_html_free")
    ML_RT_UI_FREE = sym_intern_str("grace_ui_free")
    ML_RT_HTTP_FREE = sym_intern_str("grace_http_free")
    ML_RT_JSON_FREE = sym_intern_str("grace_json_free")
    ML_RT_RNG_FREE = sym_intern_str("grace_rng_free")
    ML_RT_ATOMIC_FREE = sym_intern_str("grace_atomic_free")
    ML_RT_MUTEX_FREE = sym_intern_str("grace_mutex_free")
    ML_RT_JB_FREE = sym_intern_str("grace_jb_free")
    ML_RT_DICT_FREE = sym_intern_str("grace_dict_free")
    ML_RT_REGEX_FREE = sym_intern_str("grace_regex_free")
    ML_RT_CLI_FREE = sym_intern_str("grace_cli_free")
    ML_RT_HTTP_RESP_FREE = sym_intern_str("grace_http_resp_free")
    ML_RT_HTTP_CRESP_FREE = sym_intern_str("grace_http_cresp_free")
    ML_RT_EVLOOP_FREE = sym_intern_str("grace_evloop_free")
    ML_RT_TRAP = sym_intern_str("grace_trap")
    ML_RT_ALLOC_STRUCT_SLOW = sym_intern_str("grace_alloc_struct_slow")
    ML_RT_ALLOC = sym_intern_str("grace_alloc")
    ML_RT_ARENA_PUSH = sym_intern_str("grace_arena_push")
    ML_RT_ARENA_POP = sym_intern_str("grace_arena_pop")
    ML_RT_SIM_ENTER = sym_intern_str("grace_sim_enter")
    ML_RT_SIM_LEAVE = sym_intern_str("grace_sim_leave")
    ML_RT_SIM_RACE2 = sym_intern_str("grace_sim_race2")
    ML_RT_VEC_GROW = sym_intern_str("grace_vec_grow")
    ML_RT_VEC_POP = sym_intern_str("grace_vec_pop")
    ML_RT_VEC_CLEAR = sym_intern_str("grace_vec_clear")
    ML_RT_BYTES_GROW = sym_intern_str("grace_bytes_grow")
    ML_RT_BYTES_NEW = sym_intern_str("grace_bytes_new")
    ML_RT_BYTES_INIT = sym_intern_str("grace_bytes_init")
    ML_RT_BYTES_INIT_CAP = sym_intern_str("grace_bytes_init_cap")
    ML_RT_BYTES_INIT_ZEROED = sym_intern_str("grace_bytes_init_zeroed")
    ML_RT_VEC_INIT = sym_intern_str("grace_vec_init")
    ML_RT_VEC_INIT_CAP = sym_intern_str("grace_vec_init_cap")
    ML_RT_VEC_INIT_ZEROED = sym_intern_str("grace_vec_init_zeroed")
    ML_RT_BUF_GROW = sym_intern_str("grace_buf_grow")
    ML_RT_BUF_RESERVE = sym_intern_str("grace_buf_reserve")
    ML_RT_BUF_RESIZE_ZEROED = sym_intern_str("grace_buf_resize_zeroed")
    ML_RT_BUF_INIT_CAP = sym_intern_str("grace_buf_init_cap")
    ML_RT_BUF_INIT_ZEROED = sym_intern_str("grace_buf_init_zeroed")
    ML_RT_STR_LEN = sym_intern_str("grace_str_len")
    ML_RT_STR_EQ = sym_intern_str("grace_str_eq")
    ML_RT_STR_CMP = sym_intern_str("grace_str_cmp")
    ML_RT_STR_CONCAT = sym_intern_str("grace_str_concat")
    ML_RT_STR_BYTE_AT = sym_intern_str("grace_str_byte_at")
    ML_RT_STR_FIND = sym_intern_str("grace_str_find")
    ML_RT_STR_FROM_F64 = sym_intern_str("grace_str_from_f64")
    ML_RT_STR_FROM_U64 = sym_intern_str("grace_str_from_u64")
    ML_RT_STR_PARSE_I64_OR = sym_intern_str("grace_str_parse_i64_or")
    ML_RT_STR_PARSE_U64_OR = sym_intern_str("grace_str_parse_u64_or")
    ML_RT_STR_PARSE_F64_OR = sym_intern_str("grace_str_parse_f64_or")
    ML_RT_SB_WITH_CAP = sym_intern_str("grace_sb_with_capacity")
    ML_RT_SB_PUSH_STR = sym_intern_str("grace_sb_push_str")
    ML_RT_SB_PUSH_I64 = sym_intern_str("grace_sb_push_i64")
    ML_RT_SB_PUSH_U64 = sym_intern_str("grace_sb_push_u64")
    ML_RT_SB_PUSH_F64 = sym_intern_str("grace_sb_push_f64")
    ML_RT_SB_FINISH = sym_intern_str("grace_sb_finish")
    ML_RT_SB_LEN = sym_intern_str("grace_sb_len")
    ML_RT_SB_CAP = sym_intern_str("grace_sb_capacity")
    ML_RT_VEC_WITH_CAP = sym_intern_str("grace_vec_with_capacity")
    ML_RT_VEC_PUSH = sym_intern_str("grace_vec_push")
    ML_RT_STRVEC_WITH_CAP = sym_intern_str("grace_strvec_with_capacity")
    ML_RT_STRVEC_PUSH = sym_intern_str("grace_strvec_push")
    ML_RT_STRVEC_GET = sym_intern_str("grace_strvec_get")
    ML_RT_STRVEC_SET = sym_intern_str("grace_strvec_set")
    ML_RT_STRVEC_LEN = sym_intern_str("grace_strvec_len")
    ML_RT_MAP_GET_OR = sym_intern_str("grace_map_get_or")
    ML_RT_MAP_INSERT = sym_intern_str("grace_map_insert")
    ML_RT_MAP_LEN = sym_intern_str("grace_map_len")
    ML_RT_STRMAP_GET_OR = sym_intern_str("grace_strmap_get_or")
    ML_RT_STRMAP_INSERT = sym_intern_str("grace_strmap_insert")
    ML_RT_DICT_GET = sym_intern_str("grace_dict_get")
    ML_RT_DICT_SET = sym_intern_str("grace_dict_set")
    ML_RT_JSON_PARSE_OWNED = sym_intern_str("grace_json___parse_owned")
    ML_RT_PRINTLN_STR = sym_intern_str("grace_println_str")
    ML_RT_RT_INIT = sym_intern_str("grace_rt_init")
    ML_RT_UI_ELEM = sym_intern_str("grace_ui_elem")
    ML_RT_UI_BEGIN_CHILD = sym_intern_str("grace_ui_begin_child")
    ML_RT_UI_END_CHILD = sym_intern_str("grace_ui_end_child")
    ML_RT_UI_SET_PROP_BOOL = sym_intern_str("grace_ui_set_prop_bool")
    ML_RT_UI_SET_PROP_STR = sym_intern_str("grace_ui_set_prop_str")
    ML_RT_UI_SET_PROP_F64 = sym_intern_str("grace_ui_set_prop_f64")
    ML_RT_UI_SET_PROP_I64 = sym_intern_str("grace_ui_set_prop_i64")
    ML_RT_UI_SET_PROP_FN = sym_intern_str("grace_ui_set_prop_fn")
    ML_RT_UI_SET_STYLE = sym_intern_str("grace_ui_set_style")
    ML_RT_UI_APPEND_CHILD = sym_intern_str("grace_ui_append_child")
    ML_RT_UI_APPEND_TEXT = sym_intern_str("grace_ui_append_text")
    ML_RT_UI_APPEND_BOOL = sym_intern_str("grace_ui_append_bool")
    ML_RT_UI_APPEND_I64 = sym_intern_str("grace_ui_append_i64")
    ML_RT_UI_FRAGMENT = sym_intern_str("grace_ui_fragment")
    ML_RT_UI_PROP_F64 = sym_intern_str("grace_ui_prop_f64")
    ML_RT_HTML_WITH_CAP = sym_intern_str("grace_html_with_capacity")
    ML_RT_HTML_RAW_LEN = sym_intern_str("grace_html_raw_len")
    ML_RT_HTML_RAW = sym_intern_str("grace_html_raw")
    ML_RT_HTML_TEXT = sym_intern_str("grace_html_text")
    ML_RT_HTML_BOOL = sym_intern_str("grace_html_bool")
    ML_RT_HTML_I64 = sym_intern_str("grace_html_i64")
    ML_RT_HTML_CODE_GRACE = sym_intern_str("grace_html_code_grace")
    ML_RT_HTML_FINISH = sym_intern_str("grace_html_finish")

    MS_U8 = sym_intern_str("u8")
    MS_I8 = sym_intern_str("i8")
    MS_U16 = sym_intern_str("u16")
    MS_I16 = sym_intern_str("i16")
    MS_U32 = sym_intern_str("u32")
    MS_I32 = sym_intern_str("i32")
    MS_U64 = sym_intern_str("u64")
    MS_I64 = sym_intern_str("i64")
    MS_ISIZE = sym_intern_str("isize")
    MS_USIZE = sym_intern_str("usize")
    MS_CHAR = sym_intern_str("char")
    MS_F32 = sym_intern_str("f32")
    MS_F64 = sym_intern_str("f64")
    MS_BOOL = sym_intern_str("bool")
    MS_NAMED = sym_intern_str("__named")
    MS_CAP = sym_intern_str("cap")
    MS_RESERVE = sym_intern_str("reserve")
    MS_RESIZE_ZEROED = sym_intern_str("resize_zeroed")
    MS_PUSH_ZEROED = sym_intern_str("push_zeroed")
    MS_PUSH_BYTE = sym_intern_str("push_byte")
    MS_INSERT = sym_intern_str("insert")
    MS_FROM_STR = sym_intern_str("from_str")
    MS_PARSE_I64 = sym_intern_str("parse_i64")
    MS_PARSE_I64_OR = sym_intern_str("parse_i64_or")
    MS_PARSE_U64 = sym_intern_str("parse_u64")
    MS_PARSE_U64_OR = sym_intern_str("parse_u64_or")
    MS_RESULT = sym_intern_str("result")
    MS_BATCH = sym_intern_str("batch")
    MS_SPAWN = sym_intern_str("spawn")
    MS_TP_SUBMIT = sym_intern_str("ThreadPool_submit")
    MS_TP_TRY_SUBMIT = sym_intern_str("ThreadPool_try_submit")
    MS_ONCE_CALL = sym_intern_str("Once_call_once")
    MS_PURE_STYLE = sym_intern_str("PureStyle")
    MS_MOD_UI_PURE = sym_intern_str("std.ui_pure")
    MS_MOD_THREAD = sym_intern_str("std.thread")
    MS_MOD_SYNC_EXT = sym_intern_str("std.sync_ext")
    MS_TRUE_STR = sym_intern_str("true")
    MS_FALSE_STR = sym_intern_str("false")
    MS_HTTP_SERVER = sym_intern_str("HttpServer")

    g_ml_fast_type_lk = Vec[i64].with_capacity(512)
    g_ml_fast_simd_lk = Vec[i64].with_capacity(512)
    g_ml_fast_ftag    = Vec[i64].with_capacity(512)
    g_ml_fast_mth_fl  = Vec[i64].with_capacity(512)

    ml_reg_type_lk("bool", LK_BOOL)
    ml_reg_type_lk("f64", LK_FLOAT)
    ml_reg_type_lk("f32", LK_FLOAT)
    ml_reg_type_lk("str", LK_STR)
    ml_reg_type_lk("Bytes", LK_BYTES)
    ml_reg_type_lk("Vec", LK_VEC)
    ml_reg_type_lk("Arena", LK_ARENA)
    ml_reg_type_lk("HashMap", LK_HASHMAP)
    ml_reg_type_lk("SecureMap", LK_HASHMAP)
    ml_reg_type_lk("HashSet", LK_HASHSET)
    ml_reg_type_lk("StrMap", LK_STRMAP)
    ml_reg_type_lk("BitSet", LK_BITSET)
    ml_reg_type_lk("Deque", LK_DEQUE)
    ml_reg_type_lk("BinaryHeap", LK_HEAP)
    ml_reg_type_lk("StringBuilder", LK_SB)
    ml_reg_type_lk("StrVec", LK_STRVEC)
    ml_reg_type_lk("Html", LK_HTML)
    ml_reg_type_lk("UiNode", LK_UINODE)
    ml_reg_type_lk("App", LK_UI_APP)
    ml_reg_type_lk("Window", LK_UI_WINDOW)
    ml_reg_type_lk("Signal", LK_UI_SIGNAL)
    ml_reg_type_lk("StrSignal", LK_UI_STR_SIGNAL)
    ml_reg_type_lk("UiCanvas", LK_UI_CANVAS)
    ml_reg_type_lk("UiEvent", LK_UI_EVENT)
    ml_reg_type_lk("Color", LK_UI_COLOR)
    ml_reg_type_lk("Style", LK_UI_STYLE)
    ml_reg_type_lk("Router", LK_UI_ROUTER)
    ml_reg_type_lk("Route", LK_UI_ROUTE)
    ml_reg_type_lk("RouteCtx", LK_UI_ROUTE_CTX)
    ml_reg_type_lk("HttpServer", LK_HTTP)
    ml_reg_type_lk("JsonDoc", LK_JSON)
    ml_reg_type_lk("Rng", LK_RNG)
    ml_reg_type_lk("AtomicI64", LK_ATOMIC)
    ml_reg_type_lk("Mutex", LK_MUTEX)
    ml_reg_type_lk("JsonBuilder", LK_JSON_BUILDER)
    ml_reg_type_lk("Dict", LK_DICT)
    ml_reg_type_lk("Regex", LK_REGEX)
    ml_reg_type_lk("Cli", LK_CLI)
    ml_reg_type_lk("Request", LK_HTTP_REQ)
    ml_reg_type_lk("Response", LK_HTTP_RESP)
    ml_reg_type_lk("HttpResp", LK_HTTP_CLIENT_RESP)
    ml_reg_type_lk("EventLoop", LK_EVENT_LOOP)

    ml_reg_simd_lk("u8x16", LK_U8X16)
    ml_reg_simd_lk("u8x32", LK_U8X32)
    ml_reg_simd_lk("i32x4", LK_I32X4)
    ml_reg_simd_lk("i32x8", LK_I32X8)
    ml_reg_simd_lk("i32x16", LK_I32X16)
    ml_reg_simd_lk("i64x2", LK_I64X2)
    ml_reg_simd_lk("i64x4", LK_I64X4)
    ml_reg_simd_lk("f32x4", LK_F32X4)
    ml_reg_simd_lk("f32x8", LK_F32X8)
    ml_reg_simd_lk("f32x16", LK_F32X16)
    ml_reg_simd_lk("f64x2", LK_F64X2)
    ml_reg_simd_lk("f64x4", LK_F64X4)
    ml_reg_simd_lk("m8x16", LK_M8X16)
    ml_reg_simd_lk("m8x32", LK_M8X32)
    ml_reg_simd_lk("m32x4", LK_M32X4)
    ml_reg_simd_lk("m32x8", LK_M32X8)
    ml_reg_simd_lk("m32x16", LK_M32X16)
    ml_reg_simd_lk("m64x2", LK_M64X2)
    ml_reg_simd_lk("m64x4", LK_M64X4)

    ml_reg_ftag("u8", FT_U8)
    ml_reg_ftag("i8", FT_I8)
    ml_reg_ftag("u16", FT_U16)
    ml_reg_ftag("i16", FT_I16)
    ml_reg_ftag("u32", FT_U32)
    ml_reg_ftag("char", FT_U32)
    ml_reg_ftag("i32", FT_I32)
    ml_reg_ftag("u64", FT_U64)
    ml_reg_ftag("usize", FT_U64)
    ml_reg_ftag("f32", FT_F32)
    ml_reg_ftag("f64", FT_F64)
    ml_reg_ftag("bool", FT_BOOL)

    ml_reg_mfl("finish", MF_OWNED_STR_MTH)
    ml_reg_mfl("get_str", MF_OWNED_STR_MTH)
    ml_reg_mfl("at_str", MF_OWNED_STR_MTH)
    ml_reg_mfl("get_path", MF_OWNED_STR_MTH)
    ml_reg_mfl("to_str", MF_OWNED_STR_MTH)
    ml_reg_mfl("tag", MF_OWNED_STR_MTH)
    ml_reg_mfl("id", MF_OWNED_STR_MTH)
    ml_reg_mfl("class", MF_OWNED_STR_MTH)
    ml_reg_mfl("text", MF_OWNED_STR_MTH)
    ml_reg_mfl("prop", MF_OWNED_STR_MTH)
    ml_reg_mfl("to_json", MF_OWNED_STR_MTH)
    ml_reg_mfl("to_html", MF_OWNED_STR_MTH)
    ml_reg_mfl("join", MF_OWNED_STR_MTH)

    ml_reg_mfl("is_empty", MF_BOOL_MTH)
    ml_reg_mfl("contains", MF_BOOL_MTH)
    ml_reg_mfl("starts_with", MF_BOOL_MTH)
    ml_reg_mfl("ends_with", MF_BOOL_MTH)
    ml_reg_mfl("has_prop", MF_BOOL_MTH)
    ml_reg_mfl("is_valid", MF_BOOL_MTH)
    ml_reg_mfl("is_match", MF_BOOL_MTH)
    ml_reg_mfl("has_key", MF_BOOL_MTH)
    ml_reg_mfl("has", MF_BOOL_MTH)
    ml_reg_mfl("ok", MF_BOOL_MTH)
    ml_reg_mfl("get_bool", MF_BOOL_MTH)
    ml_reg_mfl("test", MF_BOOL_MTH)

    ml_reg_mfl("to_lower", MF_STR_OWNED_MTH)
    ml_reg_mfl("to_upper", MF_STR_OWNED_MTH)
    ml_reg_mfl("replace", MF_STR_OWNED_MTH)
    ml_reg_mfl("trim", MF_STR_OWNED_MTH)
    ml_reg_mfl("to_ascii_lower", MF_STR_OWNED_MTH)
    ml_reg_mfl("to_ascii_upper", MF_STR_OWNED_MTH)
    ml_reg_mfl("slice", MF_STR_OWNED_MTH)
    ml_reg_mfl("replace_all", MF_STR_OWNED_MTH)
    ml_reg_mfl("repeat", MF_STR_OWNED_MTH)
    ml_reg_mfl("strip_prefix", MF_STR_OWNED_MTH)
    ml_reg_mfl("strip_suffix", MF_STR_OWNED_MTH)
    ml_reg_mfl("pad_left", MF_STR_OWNED_MTH)
    ml_reg_mfl("pad_right", MF_STR_OWNED_MTH)

    ml_reg_mfl("std.enc", MF_NLL_SAFE_MOD)
    ml_reg_mfl("std.crypto", MF_NLL_SAFE_MOD)
    ml_reg_mfl("std.crypto_pure", MF_NLL_SAFE_MOD)
    ml_reg_mfl("std.hash", MF_NLL_SAFE_MOD)
    ml_reg_mfl("std.fs", MF_NLL_SAFE_MOD)
    ml_reg_mfl("std.str", MF_NLL_SAFE_MOD)
    ml_reg_mfl("std.json", MF_NLL_SAFE_MOD)
    ml_reg_mfl("std.json_pure", MF_NLL_SAFE_MOD)
    ml_reg_mfl("std.bits", MF_NLL_SAFE_MOD)
    ml_reg_mfl("std.io", MF_NLL_SAFE_MOD)
    ml_reg_mfl("std.sort", MF_NLL_SAFE_MOD)

    ml_reg_mfl("json", MF_NLL_BORROW_RECV)
    ml_reg_mfl("data_ptr", MF_NLL_BORROW_RECV)
    ml_reg_mfl("as_ptr", MF_NLL_BORROW_RECV)
    ml_reg_mfl("ptr", MF_NLL_BORROW_RECV)
    ml_reg_mfl("raw_ptr", MF_NLL_BORROW_RECV)
    ml_reg_mfl("as_bytes", MF_NLL_BORROW_RECV)
    ml_reg_mfl("as_str", MF_NLL_BORROW_RECV)
    ml_reg_mfl("view", MF_NLL_BORROW_RECV)
    ml_reg_mfl("iter", MF_NLL_BORROW_RECV)

    ml_reg_mfl("println", MF_NLL_PRINT_FN)
    ml_reg_mfl("print", MF_NLL_PRINT_FN)
    ml_reg_mfl("eprintln", MF_NLL_PRINT_FN)
    ml_reg_mfl("eprint", MF_NLL_PRINT_FN)
    ml_reg_mfl("assert", MF_NLL_PRINT_FN)

    ml_reg_mfl("eq", MF_STR_CMP_MTH | MF_BYTES_I64_MTH)
    ml_reg_mfl("cmp", MF_STR_CMP_MTH)
    ml_reg_mfl("find", MF_STR_CMP_MTH)
    ml_reg_mfl("rfind", MF_STR_CMP_MTH)
    ml_reg_mfl("find_from", MF_STR_CMP_MTH)
    ml_reg_mfl("starts_with", MF_STR_CMP_MTH)
    ml_reg_mfl("ends_with", MF_STR_CMP_MTH)
    ml_reg_mfl("count_byte", MF_STR_CMP_MTH | MF_BYTES_I64_MTH)
    ml_reg_mfl("is_valid_utf8", MF_STR_CMP_MTH)
    ml_reg_mfl("parse_i64_or", MF_STR_CMP_MTH)
    ml_reg_mfl("slice_eq", MF_BYTES_I64_MTH)
    ml_reg_mfl("slice_eq_str", MF_BYTES_I64_MTH)
    ml_reg_mfl("slice_hash", MF_BYTES_I64_MTH)
    ml_reg_mfl("slice_parse_i64", MF_BYTES_I64_MTH)
    ml_reg_mfl("find_byte", MF_BYTES_I64_MTH)

    let lim = sym_count()
    while g_ml_fast_type_lk.len() < lim { g_ml_fast_type_lk.push(0) }
    while g_ml_fast_simd_lk.len() < lim { g_ml_fast_simd_lk.push(0) }
    while g_ml_fast_ftag.len() < lim { g_ml_fast_ftag.push(0) }
    while g_ml_fast_mth_fl.len() < lim { g_ml_fast_mth_fl.push(0) }
    g_ml_fast_sym_lim = lim
    g_ml_syms_inited = 1
}

fn ml_lk_from_sym(sym: i64) -> i64 {
    if sym > 0 && sym < g_ml_fast_sym_lim { return g_ml_fast_type_lk[sym] }
    LK_SCALAR
}

fn ml_simd_lk_from_sym(sym: i64) -> i64 {
    if sym > 0 && sym < g_ml_fast_sym_lim { return g_ml_fast_simd_lk[sym] }
    0
}

fn ml_ftag_from_sym(sym: i64) -> i64 {
    if sym > 0 && sym < g_ml_fast_sym_lim { return g_ml_fast_ftag[sym] }
    FT_I64
}

fn ml_mth_fl(sym: i64) -> i64 {
    if sym > 0 && sym < g_ml_fast_sym_lim { return g_ml_fast_mth_fl[sym] }
    0
}

fn ml_init() {
    ml_init_syms()
    g_ml_cur_mod = 0
    g_ml_elided_bounds = 0
    g_ml_elided_div0 = 0
    g_ml_helper_id = 0
    g_ml_has_server_fn = 0
    g_ml_ro_oob_k = -1
    g_ml_ro_oob_m = -1
    g_ml_ro_ovf_k = -1
    g_ml_ro_ovf_m = -1
    g_ml_ro_div_k = -1
    g_ml_ro_div_m = -1
    g_ml_fid = -1
    g_ml_entry_bb = -1
    g_ml_cur_bb = -1
    g_ml_alloca_anchor = -1
    g_ml_terminated = 0
    g_ml_has_call = 0
    g_ml_fn_throws = 0
    g_ml_fn_ret_lk = LK_SCALAR
    g_ml_fn_ret_mty = MT_I64
    g_ml_fn_ret_ftag_cur = FT_I64
    g_ml_fn_ret_is_ref_cur = 0
    g_ml_want_raw_ref = 0
    g_ml_fn_sym = 0
    g_ml_fn_ast = -1
    g_ml_fn_has_ens = 0
    g_ml_in_ens = 0
    g_ml_last_block_node = -1
    g_ml_last_block_ftag = FT_I64
    g_ml_fn_has_non_i64_loc = 0
    g_ml_any_non_i64_field = 0
    g_ml_any_int_flat_vec = 0
    g_ml_arena_depth = 0
    g_ml_loc_base = 0
    g_ml_drop_base = 0
    g_ml_defer_base = 0
    g_ml_hint_p0 = 0
    g_ml_hint_p1 = 0
    g_ml_hint_s1_sym = 0
    g_ml_cur_fn_body = -1
    g_ml_infer_owned = 0
    g_ml_idx_is_byte = 0
    g_ml_su_kind = 0
    g_ml_su_velem = 0

    if g_ml_inited == 1 {
        g_ce_var_sym.clear()
        g_ce_var_kind.clear()
        g_ce_var_val.clear()
        g_ce_var_ftag.clear()
        g_ml_const_i64.clear()
        g_ml_const_kind.clear()
        g_ml_const_str_sym.clear()
        g_ml_const_str_idx.clear()
        g_ml_const_str_pool.clear()
        g_ml_const_decl.clear()
        g_ml_const_visiting.clear()
        g_ml_const_list.clear()
        g_ml_const_ftag.clear()
        g_ml_static_kind.clear()
        g_ml_static_mty.clear()
        g_ml_static_ftag.clear()
        g_ml_static_decl.clear()
        g_ml_static_stype.clear()
        g_ml_static_velem.clear()
        g_ml_static_gid.clear()
        g_ml_ui_methods.clear()
        g_ml_ui_owned.clear()
        g_ml_ui_sym_cache.clear()
        g_ml_exports.clear()
        g_ml_fn_ret_kind.clear()
        g_ml_fn_ret_mtys.clear()
        g_ml_fn_ret_ftag.clear()
        g_ml_fn_ret_stype.clear()
        g_ml_fn_ret_tkinds.clear()
        g_ml_fn_ret_velem.clear()
        g_ml_fn_pmty_off.clear()
        g_ml_pmty_pool.clear()
        g_ml_fn_param_count.clear()
        g_ml_fn_ref_mask.clear()
        g_ml_fn_ret_is_ref.clear()
        g_ml_fn_ret_borrowed.clear()
        g_ml_fn_take_mask.clear()
        g_ml_fn_take_str_mask.clear()
        g_ml_take_self_mths.clear()
        g_ml_struct_is_copy.clear()
        g_ml_fn_thunk_gid.clear()
        g_ml_fn_thunk_fid.clear()
        g_ml_throwing_fns.clear()
        g_ml_defined_fns.clear()
        g_ml_ext_fn_ret_lk.clear()
        g_ml_impl_mth.clear()
        g_ml_struct_drop_fn.clear()
        g_ml_runtime.clear()
        g_ml_str_fns.clear()
        g_ml_owner.clear()
        g_ml_sym_to_fid.clear()
        g_ml_rt_resolve_fid.clear()
        g_ml_fid_sym.clear()
        g_ml_fid_ast.clear()
        g_ml_fid_pmty_off.clear()
        g_ml_fid_pcount.clear()
        g_ml_fid_flags.clear()
        g_ml_lit_ro.clear()
        g_ml_inst_rt_cache.clear()
        g_ml_static_rt_cache.clear()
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
        g_ml_var_tag.clear()
        g_ml_var_arity.clear()
        g_ml_var_fb_enum.clear()
        ml_loc_truncate(0)
        g_ml_drop_sym.clear()
        g_ml_drop_kind.clear()
        g_ml_drop_slot.clear()
        g_ml_drop_sfn.clear()
        g_ml_drop_lu.clear()
        g_ml_drop_pin.clear()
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
        g_ml_cur_ret_gen += 1
        g_nll_sym.clear()
        g_nll_lu.clear()
        g_nll_pin.clear()
        g_ml_coerced_args.clear()
        g_ml_tmp_args.clear()
        g_ml_call_args.clear()
        g_ml_arg_stk.clear()
        ml_ensure_sym_arrays()
        return
    }

    g_ce_var_sym         = Vec[i64].with_capacity(32)
    g_ce_var_kind        = Vec[i64].with_capacity(32)
    g_ce_var_val         = Vec[i64].with_capacity(32)
    g_ce_var_ftag        = Vec[i64].with_capacity(32)
    g_ml_const_i64       = HashMap.with_capacity(256)
    g_ml_const_kind      = HashMap.with_capacity(256)
    g_ml_const_str_sym   = HashMap.with_capacity(32)
    g_ml_const_str_idx   = HashMap.with_capacity(16)
    g_ml_const_str_pool  = StrVec.with_capacity(16)
    g_ml_const_decl      = HashMap.with_capacity(16)
    g_ml_const_visiting  = HashMap.with_capacity(8)
    g_ml_const_list      = Vec[i64].with_capacity(16)
    g_ml_const_ftag      = HashMap.with_capacity(8)
    g_ml_static_kind     = HashMap.with_capacity(256)
    g_ml_static_mty      = HashMap.with_capacity(256)
    g_ml_static_ftag     = HashMap.with_capacity(8)
    g_ml_static_decl     = HashMap.with_capacity(256)
    g_ml_static_stype    = HashMap.with_capacity(64)
    g_ml_static_velem    = HashMap.with_capacity(64)
    g_ml_static_gid      = HashMap.with_capacity(256)
    g_ml_ui_methods      = HashMap.with_capacity(32)
    g_ml_ui_owned        = HashMap.with_capacity(32)
    g_ml_ui_sym_cache    = HashMap.with_capacity(64)
    g_ml_exports         = Vec[i64].with_capacity(16)
    g_ml_fn_ret_kind     = HashMap.with_capacity(1024)
    g_ml_fn_ret_mtys     = HashMap.with_capacity(1024)
    g_ml_fn_ret_ftag     = HashMap.with_capacity(8)
    g_ml_fn_ret_stype    = HashMap.with_capacity(128)
    g_ml_fn_ret_tkinds   = HashMap.with_capacity(64)
    g_ml_fn_ret_velem    = HashMap.with_capacity(64)
    g_ml_fn_pmty_off     = HashMap.with_capacity(1024)
    g_ml_pmty_pool       = Vec[i64].with_capacity(4096)
    g_ml_fn_param_count  = HashMap.with_capacity(1024)
    g_ml_fn_ref_mask     = HashMap.with_capacity(128)
    g_ml_fn_ret_is_ref   = HashMap.with_capacity(32)
    g_ml_fn_ret_borrowed = HashMap.with_capacity(64)
    g_ml_fn_take_mask    = HashMap.with_capacity(64)
    g_ml_fn_take_str_mask = HashMap.with_capacity(32)
    g_ml_take_self_mths  = HashMap.with_capacity(32)
    g_ml_struct_is_copy  = HashMap.with_capacity(16)
    g_ml_fn_thunk_gid    = HashMap.with_capacity(64)
    g_ml_fn_thunk_fid    = HashMap.with_capacity(64)
    g_ml_throwing_fns    = HashMap.with_capacity(64)
    g_ml_defined_fns     = HashMap.with_capacity(1024)
    g_ml_ext_fn_ret_lk   = HashMap.with_capacity(64)
    g_ml_impl_mth        = HashMap.with_capacity(256)
    g_ml_struct_drop_fn  = HashMap.with_capacity(32)
    g_ml_runtime         = HashMap.with_capacity(512)
    g_ml_str_fns         = Vec[i64].with_capacity(128)
    g_ml_owner           = HashMap.with_capacity(128)
    g_ml_sym_to_fid      = HashMap.with_capacity(1024)
    g_ml_rt_resolve_fid  = HashMap.with_capacity(512)
    g_ml_fid_sym         = Vec[i64].with_capacity(512)
    g_ml_fid_ast         = Vec[i64].with_capacity(512)
    g_ml_fid_pmty_off    = Vec[i64].with_capacity(512)
    g_ml_fid_pcount      = Vec[i64].with_capacity(512)
    g_ml_fid_flags       = Vec[i64].with_capacity(512)
    g_ml_lit_ro          = HashMap.with_capacity(512)
    g_ml_inst_rt_cache   = HashMap.with_capacity(256)
    g_ml_static_rt_cache = HashMap.with_capacity(128)
    g_ml_struct_fidx     = HashMap.with_capacity(256)
    g_ml_struct_foff     = HashMap.with_capacity(256)
    g_ml_struct_ftag     = HashMap.with_capacity(256)
    g_ml_struct_fkind    = HashMap.with_capacity(256)
    g_ml_struct_fstype   = HashMap.with_capacity(64)
    g_ml_struct_fvelem   = HashMap.with_capacity(64)
    g_ml_struct_flen     = HashMap.with_capacity(64)
    g_ml_struct_size     = HashMap.with_capacity(64)
    g_ml_struct_align    = HashMap.with_capacity(64)
    g_ml_enum_niche      = HashMap.with_capacity(32)
    g_ml_var_tag         = HashMap.with_capacity(64)
    g_ml_var_arity       = HashMap.with_capacity(64)
    g_ml_var_fb_enum     = HashMap.with_capacity(64)
    g_ml_sym_to_loc      = Vec[i64].with_capacity(sym_count() + 256)
    g_ml_loc_sym         = Vec[i64].with_capacity(128)
    g_ml_loc_prev        = Vec[i64].with_capacity(128)
    g_ml_loc_slot        = Vec[i64].with_capacity(128)
    g_ml_loc_kind        = Vec[i64].with_capacity(128)
    g_ml_loc_mty         = Vec[i64].with_capacity(128)
    g_ml_loc_vsub        = Vec[i64].with_capacity(128)
    g_ml_loc_stype       = Vec[i64].with_capacity(128)
    g_ml_loc_tkinds      = Vec[i64].with_capacity(128)
    g_ml_loc_velem       = Vec[i64].with_capacity(128)
    g_ml_loc_is_ptr      = Vec[i64].with_capacity(128)
    g_ml_loc_ftag        = Vec[i64].with_capacity(128)
    g_ml_loc_ref_ty      = Vec[i64].with_capacity(128)
    g_ml_drop_sym        = Vec[i64].with_capacity(128)
    g_ml_drop_kind       = Vec[i64].with_capacity(128)
    g_ml_drop_slot       = Vec[i64].with_capacity(128)
    g_ml_drop_sfn        = Vec[i64].with_capacity(128)
    g_ml_drop_lu         = Vec[i64].with_capacity(128)
    g_ml_drop_pin        = Vec[i64].with_capacity(128)
    g_ml_defer_expr      = Vec[i64].with_capacity(32)
    g_ml_defer_is_err    = Vec[i64].with_capacity(32)
    g_ml_loop_cont       = Vec[i64].with_capacity(16)
    g_ml_loop_exit       = Vec[i64].with_capacity(16)
    g_ml_loop_rslot      = Vec[i64].with_capacity(16)
    g_ml_loop_rmty       = Vec[i64].with_capacity(16)
    g_ml_loop_broke      = Vec[i64].with_capacity(16)
    g_ml_loop_cont_hit   = Vec[i64].with_capacity(16)
    g_ml_loop_dmark      = Vec[i64].with_capacity(16)
    g_ml_loop_defmark    = Vec[i64].with_capacity(16)
    g_ml_catch_bb        = Vec[i64].with_capacity(16)
    g_ml_catch_eslot     = Vec[i64].with_capacity(16)
    g_ml_catch_dmark     = Vec[i64].with_capacity(16)
    g_ml_catch_defmark   = Vec[i64].with_capacity(16)
    g_ml_catch_type      = Vec[i64].with_capacity(16)
    g_ml_ret_gen         = Vec[i64].with_capacity(sym_count() + 256)
    g_ml_no_unbox_gen    = Vec[i64].with_capacity(sym_count() + 256)
    g_nll_slot           = Vec[i64].with_capacity(sym_count() + 256)
    g_nll_sym            = Vec[i64].with_capacity(128)
    g_nll_lu             = Vec[i64].with_capacity(128)
    g_nll_pin            = Vec[i64].with_capacity(128)
    g_ml_coerced_args    = Vec[i64].with_capacity(16)
    g_ml_tmp_args        = Vec[i64].with_capacity(16)
    g_ml_call_args       = Vec[i64].with_capacity(16)
    g_ml_arg_stk         = Vec[i64].with_capacity(64)
    g_ml_phi_bbs         = Vec[i64].with_capacity(2)
    g_ml_phi_vals        = Vec[i64].with_capacity(2)
    g_ml_phi_bbs.push(0); g_ml_phi_bbs.push(0)
    g_ml_phi_vals.push(0); g_ml_phi_vals.push(0)
    g_ml_empty_args      = Vec[i64].new()
    ml_ensure_sym_arrays()
    g_ml_inited          = 1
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
        let lsym: i64 = g_n_sym1[ty]
        if lsym == MS_F64 { return MT_F64 }
        if lsym == MS_F32 { return MT_F32 }
        if lsym == MS_BOOL { return MT_BOOL }
        let lk = ml_lk_from_sym(lsym)
        if lk != LK_SCALAR { return ml_lk_to_mty(lk) }
        let st = ml_resolve_type_struct_in(ty, g_ml_cur_mod)
        if st > 0 { return MT_PTR }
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

fn ml_drop_sym_id(k: i64) -> i64 {
    if k == LK_OWNED_STR        { return ML_RT_STR_FREE }
    if k == LK_VEC              { return ML_RT_VEC_FREE }
    if k == LK_STACK_VEC        { return ML_RT_VEC_DROP_BUF }
    if k == LK_FLAT_VEC         { return ML_RT_BYTES_FREE }
    if k == LK_STACK_FLAT_VEC   { return ML_RT_BYTES_DROP_BUF }
    if k == LK_BYTES            { return ML_RT_BYTES_FREE }
    if k == LK_STACK_BYTES      { return ML_RT_BYTES_DROP_BUF }
    if k == LK_ARENA            { return ML_RT_ARENA_FREE }
    if k == LK_HASHMAP          { return ML_RT_MAP_FREE }
    if k == LK_HASHSET          { return ML_RT_SET_FREE }
    if k == LK_STRMAP           { return ML_RT_STRMAP_FREE }
    if k == LK_BITSET           { return ML_RT_BITSET_FREE }
    if k == LK_DEQUE            { return ML_RT_DEQUE_FREE }
    if k == LK_HEAP             { return ML_RT_HEAP_FREE }
    if k == LK_SB               { return ML_RT_SB_FREE }
    if k == LK_STRVEC           { return ML_RT_STRVEC_FREE }
    if k == LK_HTML             { return ML_RT_HTML_FREE }
    if k == LK_UINODE           { return ML_RT_UI_FREE }
    if k == LK_HTTP             { return ML_RT_HTTP_FREE }
    if k == LK_JSON             { return ML_RT_JSON_FREE }
    if k == LK_RNG              { return ML_RT_RNG_FREE }
    if k == LK_ATOMIC           { return ML_RT_ATOMIC_FREE }
    if k == LK_MUTEX            { return ML_RT_MUTEX_FREE }
    if k == LK_JSON_BUILDER     { return ML_RT_JB_FREE }
    if k == LK_DICT             { return ML_RT_DICT_FREE }
    if k == LK_REGEX            { return ML_RT_REGEX_FREE }
    if k == LK_CLI              { return ML_RT_CLI_FREE }
    if k == LK_HTTP_RESP        { return ML_RT_HTTP_RESP_FREE }
    if k == LK_HTTP_CLIENT_RESP { return ML_RT_HTTP_CRESP_FREE }
    if k == LK_EVENT_LOOP       { return ML_RT_EVLOOP_FREE }
    0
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

fn ml_const_sym_str(mut m: MirMod, sid: i64) -> i64 {
    var ro = g_ml_lit_ro.get_or(sid, -1)
    if ro < 0 {
        ro = mir_intern_str(mut m, ast_sym_or_lit(sid))
        g_ml_lit_ro.insert(sid, ro)
    }
    let v = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CONST_STR, MT_PTR, 0, v, -1, -1, -1, ro)
    v
}

fn ml_const_ast_str0(mut m: MirMod, node: i64) -> i64 {
    let sid: i64 = g_n_sym0[node]
    var ro = g_ml_lit_ro.get_or(sid, -1)
    if ro < 0 {
        ro = mir_intern_str(mut m, ast_str0(node))
        g_ml_lit_ro.insert(sid, ro)
    }
    let v = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CONST_STR, MT_PTR, 0, v, -1, -1, -1, ro)
    v
}

fn ml_const_ast_str1(mut m: MirMod, node: i64) -> i64 {
    let sid: i64 = g_n_sym1[node]
    var ro = g_ml_lit_ro.get_or(sid, -1)
    if ro < 0 {
        ro = mir_intern_str(mut m, ast_str1(node))
        g_ml_lit_ro.insert(sid, ro)
    }
    let v = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CONST_STR, MT_PTR, 0, v, -1, -1, -1, ro)
    v
}

// Only materialize a static and its initializer when emitting a reference.
// In particular a server-only global cannot put its bytes into a web image.
fn ml_static_id_sym(mut m: MirMod, sym: i64) -> i64 {
    let cached = g_ml_static_gid.get_or(sym, -1)
    if cached >= 0 { return cached }
    let decl = g_ml_static_decl.get_or(sym, -1)
    if decl < 0 { return -1 }
    let sname = sym_str(sym)
    let init = g_n_i1[decl]
    var gid: i64 = -1
    if init >= 0 && (g_n_kind[init] == NK_LIT_STR || g_n_kind[init] == NK_LIT_CSTR) {
        let sid: i64 = g_n_sym0[init]
        var ro = g_ml_lit_ro.get_or(sid, -1)
        if ro < 0 {
            ro = mir_intern_str(mut m, ast_str0(init))
            g_ml_lit_ro.insert(sid, ro)
        }
        gid = mir_add_global_ro(mut m, sname, 8, ro)
    } else {
        let saved = g_ml_cur_mod
        g_ml_cur_mod = g_n_mod[decl]
        ml_ce_eval_top(init)
        let ck = g_ce_kind
        var value = g_ce_val
        let err_msg = g_ce_err_msg
        g_ml_cur_mod = saved
        if ck == CE_ERR {
            diag_error(
                "const_eval",
                str.concat("cannot evaluate static initializer for `", str.concat(ast_str0(decl), str.concat("`: ", err_msg))),
                g_n_start[decl], g_n_end[decl],
                "use a compile-time constant expression"
            )
            gid = mir_add_global(mut m, sname, 8, 0)
        } else if ck == CE_STR {
            let ro = mir_intern_str(mut m, g_ml_const_str_pool.get(value))
            gid = mir_add_global_ro(mut m, sname, 8, ro)
        } else {
            let decl_ty = g_n_i0[decl]
            let decl_lk = g_ml_static_kind.get_or(sym, LK_SCALAR)
            if decl_lk == LK_SCALAR && ck == CE_INT {
                value = ml_ce_narrow(value, ml_ftag_from_type_node(decl_ty))
            }
            gid = mir_add_global(mut m, sname, 8, value)
        }
    }
    g_ml_static_gid.insert(sym, gid)
    gid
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

/// Converts unsigned 64-bit integer `v0` (`0..=2^64-1`) to IEEE-754 `f64`
/// with exact round-to-nearest-even using backend-independent MIR ops.
fn ml_emit_u64_to_f64(mut m: MirMod, v0: i64) -> i64 {
    let iv = ml_ensure_ty(mut m, v0, MT_I64)
    let slot = ml_alloc_typed_slot(mut m, MT_F64)
    let pos_bb = mir_add_bb(mut m, g_ml_fid)
    let neg_bb = mir_add_bb(mut m, g_ml_fid)
    let done_bb = mir_add_bb(mut m, g_ml_fid)
    ml_emit_br_icmp(mut m, CC_SLT, iv, ml_const_i64(mut m, 0), neg_bb, pos_bb)

    ml_switch_bb(pos_bb)
    let r_pos = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_I64_TO_F64, MT_F64, 0, r_pos, iv, -1, -1, 0)
    ml_store_slot(mut m, slot, MT_F64, 0, r_pos)
    ml_emit_jmp(mut m, done_bb)

    ml_switch_bb(neg_bb)
    let shr = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LSHR, MT_I64, 0, shr, iv, ml_const_i64(mut m, 1), -1, 0)
    let lobit = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_AND, MT_I64, 0, lobit, iv, ml_const_i64(mut m, 1), -1, 0)
    let half = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_OR, MT_I64, 0, half, shr, lobit, -1, 0)
    let fh = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_I64_TO_F64, MT_F64, 0, fh, half, -1, -1, 0)
    let r_neg = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_FADD, MT_F64, 0, r_neg, fh, fh, -1, 0)
    ml_store_slot(mut m, slot, MT_F64, 0, r_neg)
    ml_emit_jmp(mut m, done_bb)

    ml_switch_bb(done_bb)
    ml_load_slot(mut m, slot, MT_F64, 0)
}

/// Converts IEEE-754 `f64`/`f32` `v0` to unsigned 64-bit integer (`u64` in `MT_I64`)
/// using backend-independent MIR ops (handles values `>= 2^63` without signed overflow).
fn ml_emit_f64_to_u64(mut m: MirMod, v0: i64) -> i64 {
    let fv = ml_ensure_ty(mut m, v0, MT_F64)
    let two63 = ml_const_f64_bits(mut m, 0x43E0000000000000)
    let is_hi = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_FCMP, MT_BOOL, CC_SGE, is_hi, fv, two63, -1, 0)
    let slot = ml_alloc_typed_slot(mut m, MT_I64)
    let hi_bb = mir_add_bb(mut m, g_ml_fid)
    let lo_bb = mir_add_bb(mut m, g_ml_fid)
    let done_bb = mir_add_bb(mut m, g_ml_fid)
    ml_emit_br(mut m, is_hi, hi_bb, lo_bb)

    ml_switch_bb(hi_bb)
    let adj = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_FSUB, MT_F64, 0, adj, fv, two63, -1, 0)
    let iv_hi = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_I64, MT_I64, 0, iv_hi, adj, -1, -1, 0)
    let r_hi = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_OR, MT_I64, 0, r_hi, iv_hi, ml_const_i64(mut m, -9223372036854775807 - 1), -1, 0)
    ml_store_slot(mut m, slot, MT_I64, 0, r_hi)
    ml_emit_jmp(mut m, done_bb)

    ml_switch_bb(lo_bb)
    let iv_lo = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_I64, MT_I64, 0, iv_lo, fv, -1, -1, 0)
    ml_store_slot(mut m, slot, MT_I64, 0, iv_lo)
    ml_emit_jmp(mut m, done_bb)

    ml_switch_bb(done_bb)
    ml_load_slot(mut m, slot, MT_I64, 0)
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

fn ml_emit_trap_ro(mut m: MirMod, kro: i64, mro: i64) {
    if g_ml_terminated != 0 { return }
    let kv = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CONST_STR, MT_PTR, 0, kv, -1, -1, -1, kro)
    let mv = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_CONST_STR, MT_PTR, 0, mv, -1, -1, -1, mro)
    let _ = ml_emit_rt_call2(mut m, ML_RT_TRAP, MT_VOID, kv, mv)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_UNREACHABLE, MT_VOID, 0, -1, -1, -1, -1, 0)
    g_ml_terminated = 1
}

fn ml_emit_trap_oob(mut m: MirMod) {
    if g_ml_terminated != 0 { return }
    if g_ml_ro_oob_k < 0 {
        g_ml_ro_oob_k = mir_intern_str(mut m, "index_oob")
        g_ml_ro_oob_m = mir_intern_str(mut m, "index out of bounds")
    }
    ml_emit_trap_ro(mut m, g_ml_ro_oob_k, g_ml_ro_oob_m)
}

fn ml_emit_trap_ovf(mut m: MirMod) {
    if g_ml_terminated != 0 { return }
    if g_ml_ro_ovf_k < 0 {
        g_ml_ro_ovf_k = mir_intern_str(mut m, "overflow")
        g_ml_ro_ovf_m = mir_intern_str(mut m, "integer overflow")
    }
    ml_emit_trap_ro(mut m, g_ml_ro_ovf_k, g_ml_ro_ovf_m)
}

fn ml_emit_trap_div0(mut m: MirMod) {
    if g_ml_terminated != 0 { return }
    if g_ml_ro_div_k < 0 {
        g_ml_ro_div_k = mir_intern_str(mut m, "div_by_zero")
        g_ml_ro_div_m = mir_intern_str(mut m, "division by zero")
    }
    ml_emit_trap_ro(mut m, g_ml_ro_div_k, g_ml_ro_div_m)
}

fn ml_emit_trap(mut m: MirMod, kind: str, msg: str) {
    if g_ml_terminated != 0 { return }
    let kv = ml_const_str(mut m, kind)
    let mv = ml_const_str(mut m, msg)
    let _ = ml_emit_rt_call2(mut m, ML_RT_TRAP, MT_VOID, kv, mv)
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

fn ml_emit_rt_call_sym(mut m: MirMod, sym_id: i64, ret_ty: i64, args: Vec[i64]) -> i64 {
    g_ml_has_call = 1
    var packed = g_ml_rt_resolve_fid.get_or(sym_id, -1)
    var fid: i64 = -1
    var release_struct = false
    if packed >= 0 {
        fid = packed >> 1
        release_struct = (packed & 1) != 0
    } else {
        fid = ml_queue_fn_sym(mut m, sym_id)
        if fid < 0 {
            let target = native_std_symbol(sym_str(sym_id))
            if str.len(target) > 0 {
                fid = ml_queue_fn_sym(mut m, sym_intern_str(target))
                release_struct = str.ends_with(target, "___drop")
            }
        }
        if fid >= 0 {
            g_ml_rt_resolve_fid.insert(sym_id, (fid << 1) | (if release_struct { 1 } else { 0 }))
        }
    }
    if fid >= 0 {
        let actual_ret = m.fn_ret_ty[fid]
        var dst: i64 = -1
        if actual_ret != MT_VOID { dst = mir_new_vreg(mut m, actual_ret) }
        let nargs = args.len()
        let poff: i64 = if fid < g_ml_fid_pmty_off.len() { g_ml_fid_pmty_off[fid] } else { -1 }
        let pcnt: i64 = if fid < g_ml_fid_pcount.len() { g_ml_fid_pcount[fid] } else { 0 }
        var need_coerce = false
        var i: i64 = 0
        while i < nargs {
            let pty = if poff >= 0 && i < pcnt { g_ml_pmty_pool[poff + i] } else { MT_I64 }
            let av: i64 = args[i]
            if av < 0 || m.vreg_ty[av] != pty { need_coerce = true; break }
            i += 1
        }
        if !need_coerce {
            let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL, actual_ret, dst, -1, fid, args)
        } else {
            g_ml_coerced_args.clear()
            i = 0
            while i < nargs {
                let pty = if poff >= 0 && i < pcnt { g_ml_pmty_pool[poff + i] } else { MT_I64 }
                g_ml_coerced_args.push(ml_ensure_ty(mut m, args[i], pty))
                i += 1
            }
            let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL, actual_ret, dst, -1, fid, g_ml_coerced_args)
        }
        // __drop releases fields. Release the handle with the same allocator
        // as ordinary struct drops after the destructor has returned.
        if release_struct { let _ = ml_emit_rt_call_sym(mut m, ML_RT_FREE, MT_VOID, args) }
        if ret_ty == MT_VOID { return -1 }
        if dst < 0 { return ml_zero_val(mut m, ret_ty, VSUB_I64X2) }
        if (actual_ret == MT_F64 || actual_ret == MT_F32) && ret_ty == MT_I64 { return dst }
        return ml_ensure_ty(mut m, dst, ret_ty)
    }
    let f = g_ml_defined_fns.get_or(g_ml_fn_sym, -1)
    let at = if f < 0 { 0 } else { g_n_start[f] }
    diag_error("native_runtime", str.concat("missing Grace runtime function ", sym_str(sym_id)), at, at, "")
    ml_zero_val(mut m, ret_ty, VSUB_I64X2)
}

fn ml_emit_rt_call0(mut m: MirMod, sym_id: i64, ret_ty: i64) -> i64 {
    ml_emit_rt_call_sym(mut m, sym_id, ret_ty, g_ml_empty_args)
}

fn ml_emit_rt_call1(mut m: MirMod, sym_id: i64, ret_ty: i64, a0: i64) -> i64 {
    g_ml_tmp_args.clear()
    g_ml_tmp_args.push(a0)
    ml_emit_rt_call_sym(mut m, sym_id, ret_ty, g_ml_tmp_args)
}

fn ml_emit_rt_call2(mut m: MirMod, sym_id: i64, ret_ty: i64, a0: i64, a1: i64) -> i64 {
    g_ml_tmp_args.clear()
    g_ml_tmp_args.push(a0)
    g_ml_tmp_args.push(a1)
    ml_emit_rt_call_sym(mut m, sym_id, ret_ty, g_ml_tmp_args)
}

fn ml_emit_rt_call3(mut m: MirMod, sym_id: i64, ret_ty: i64, a0: i64, a1: i64, a2: i64) -> i64 {
    g_ml_tmp_args.clear()
    g_ml_tmp_args.push(a0)
    g_ml_tmp_args.push(a1)
    g_ml_tmp_args.push(a2)
    ml_emit_rt_call_sym(mut m, sym_id, ret_ty, g_ml_tmp_args)
}

fn ml_emit_rt_call4(mut m: MirMod, sym_id: i64, ret_ty: i64, a0: i64, a1: i64, a2: i64, a3: i64) -> i64 {
    g_ml_tmp_args.clear()
    g_ml_tmp_args.push(a0)
    g_ml_tmp_args.push(a1)
    g_ml_tmp_args.push(a2)
    g_ml_tmp_args.push(a3)
    ml_emit_rt_call_sym(mut m, sym_id, ret_ty, g_ml_tmp_args)
}

/// Resolve a runtime operation to a Grace function before emitting a call.
pub fn ml_emit_rt_call(mut m: MirMod, sym: str, ret_ty: i64, args: Vec[i64]) -> i64 {
    ml_emit_rt_call_sym(mut m, sym_intern_str(sym), ret_ty, args)
}

fn ml_emit_phi2(mut m: MirMod, bb: i64, ty: i64, dst: i64, b0: i64, v0: i64, b1: i64, v1: i64) {
    g_ml_phi_bbs[0] = b0
    g_ml_phi_bbs[1] = b1
    g_ml_phi_vals[0] = v0
    g_ml_phi_vals[1] = v1
    let _ = mir_emit_phi(mut m, bb, ty, dst, g_ml_phi_bbs, g_ml_phi_vals)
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
    let sp = ml_emit_rt_call1(mut m, ML_RT_ALLOC_STRUCT_SLOW, MT_PTR, ml_const_i64(mut m, sz))
    ml_emit_jmp(mut m, done_bb)

    ml_switch_bb(done_bb)
    let res = mir_new_vreg(mut m, MT_PTR)
    ml_emit_phi2(mut m, g_ml_cur_bb, MT_PTR, res, fast_bb, cur, slow_bb, sp)
    res
}

// ===========================================================================
// 5. Lexical Local, Drop, Defer, Loop & Catch Stack Management (O(1) Symbol-Driven)
// ===========================================================================

fn ml_loc_push_all_sym(sym: i64, slot: i64, kind: i64, mty: i64, vsub: i64, stype: i64, tkinds: i64, velem: i64, is_ptr: i64) {
    let idx = g_ml_loc_kind.len()
    let prev = if sym > 0 && sym < g_ml_sym_to_loc.len() { g_ml_sym_to_loc[sym] } else { -1 }
    g_ml_loc_sym.push(sym)
    g_ml_loc_prev.push(prev)
    g_ml_loc_slot.push(slot)
    g_ml_loc_kind.push(kind)
    g_ml_loc_mty.push(mty)
    g_ml_loc_vsub.push(vsub)
    g_ml_loc_stype.push(stype)
    g_ml_loc_tkinds.push(tkinds)
    g_ml_loc_velem.push(velem)
    g_ml_loc_is_ptr.push(is_ptr)
    g_ml_loc_ftag.push(FT_I64)
    g_ml_loc_ref_ty.push(-1)
    if sym > 0 {
        if sym >= g_ml_sym_to_loc.len() { ml_ensure_sym_arrays() }
        g_ml_sym_to_loc[sym] = idx
    }
}

fn ml_loc_push_sym(sym: i64, slot: i64, kind: i64, stype: i64) {
    let mty = ml_lk_to_mty(kind)
    let vsub = ml_lk_to_vsub(kind)
    ml_loc_push_all_sym(sym, slot, kind, mty, vsub, stype, 0, 0, 0)
}

fn ml_loc_truncate(mark: i64) {
    let cur = g_ml_loc_kind.len()
    if cur <= mark { return }
    var i: i64 = cur - 1
    while i >= mark {
        let sym: i64 = g_ml_loc_sym[i]
        if sym > 0 { g_ml_sym_to_loc[sym] = g_ml_loc_prev[i] }
        i -= 1
    }
    g_ml_loc_sym.set_len(mark)
    g_ml_loc_prev.set_len(mark)
    g_ml_loc_slot.set_len(mark)
    g_ml_loc_kind.set_len(mark)
    g_ml_loc_mty.set_len(mark)
    g_ml_loc_vsub.set_len(mark)
    g_ml_loc_stype.set_len(mark)
    g_ml_loc_tkinds.set_len(mark)
    g_ml_loc_velem.set_len(mark)
    g_ml_loc_is_ptr.set_len(mark)
    g_ml_loc_ftag.set_len(mark)
    g_ml_loc_ref_ty.set_len(mark)
}

fn ml_loc_find_sym(sym: i64) -> i64 {
    if sym <= 0 || sym >= g_ml_sym_to_loc.len() { return -1 }
    let idx: i64 = g_ml_sym_to_loc[sym]
    if idx >= g_ml_loc_base { return idx }
    -1
}

pub fn ml_loc_find(name: str) -> i64 {
    ml_loc_find_sym(sym_intern_str(name))
}

fn ml_defer_push(expr: i64, is_err: i64) {
    g_ml_defer_expr.push(expr)
    g_ml_defer_is_err.push(is_err)
}

fn ml_defer_truncate(mark: i64) {
    if g_ml_defer_expr.len() > mark {
        g_ml_defer_expr.set_len(mark)
        g_ml_defer_is_err.set_len(mark)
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

fn ml_struct_drop_sym_id(st_sym: i64) -> i64 {
    if st_sym <= 0 { return 0 }
    g_ml_struct_drop_fn.get_or(st_sym, 0)
}

fn ml_drop_push_ex(sym: i64, kind: i64, slot: i64, sfn: i64, lu: i64, pin: i64) {
    g_ml_drop_sym.push(sym)
    g_ml_drop_kind.push(kind)
    g_ml_drop_slot.push(slot)
    g_ml_drop_sfn.push(sfn)
    g_ml_drop_lu.push(lu)
    g_ml_drop_pin.push(pin)
}

fn ml_drop_truncate(mark: i64) {
    if g_ml_drop_kind.len() > mark {
        g_ml_drop_sym.set_len(mark)
        g_ml_drop_kind.set_len(mark)
        g_ml_drop_slot.set_len(mark)
        g_ml_drop_sfn.set_len(mark)
        g_ml_drop_lu.set_len(mark)
        g_ml_drop_pin.set_len(mark)
    }
}

fn ml_emit_drop_ptr_val_sym(mut m: MirMod, v: i64, dsym: i64, sdrop_fn: i64) {
    if g_ml_terminated != 0 { return }
    let p = ml_ensure_ty(mut m, v, MT_PTR)
    let z = ml_const_i64(mut m, 0)
    let do_bb = mir_add_bb(mut m, g_ml_fid)
    let skip_bb = mir_add_bb(mut m, g_ml_fid)
    ml_emit_br_icmp(mut m, CC_NE, p, z, do_bb, skip_bb)

    ml_switch_bb(do_bb)
    if sdrop_fn > 0 {
        let _ = ml_emit_rt_call1(mut m, sdrop_fn, MT_VOID, p)
        let _ = ml_emit_rt_call1(mut m, ML_RT_STR_FREE, MT_VOID, p)
    } else if dsym > 0 {
        let _ = ml_emit_rt_call1(mut m, dsym, MT_VOID, p)
    }
    ml_emit_jmp(mut m, skip_bb)
    ml_switch_bb(skip_bb)
}

fn ml_emit_drop_one_sym(mut m: MirMod, kind: i64, slot: i64, sfn: i64) {
    if g_ml_terminated != 0 { return }
    if kind == LK_STRUCT_DROP {
        if sfn <= 0 { return }
        let v = ml_load_slot(mut m, slot, MT_PTR, 0)
        let z = ml_const_i64(mut m, 0)
        let do_bb = mir_add_bb(mut m, g_ml_fid)
        let skip_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_NE, v, z, do_bb, skip_bb)
        ml_switch_bb(do_bb)
        let _ = ml_emit_rt_call1(mut m, sfn, MT_VOID, v)
        let _ = ml_emit_rt_call1(mut m, ML_RT_STR_FREE, MT_VOID, v)
        ml_store_slot(mut m, slot, MT_PTR, 0, ml_zero_val(mut m, MT_PTR, 0))
        ml_emit_jmp(mut m, skip_bb)
        ml_switch_bb(skip_bb)
        return
    }
    let dsym = ml_drop_sym_id(kind)
    if dsym <= 0 { return }
    let v = ml_load_slot(mut m, slot, MT_PTR, 0)
    let z = ml_const_i64(mut m, 0)
    let do_bb = mir_add_bb(mut m, g_ml_fid)
    let skip_bb = mir_add_bb(mut m, g_ml_fid)
    ml_emit_br_icmp(mut m, CC_NE, v, z, do_bb, skip_bb)
    ml_switch_bb(do_bb)
    let _ = ml_emit_rt_call1(mut m, dsym, MT_VOID, v)
    ml_store_slot(mut m, slot, MT_PTR, 0, ml_zero_val(mut m, MT_PTR, 0))
    ml_emit_jmp(mut m, skip_bb)
    ml_switch_bb(skip_bb)
}

fn ml_emit_drops_from_sym(mut m: MirMod, mark: i64, skip_sym: i64) {
    var i: i64 = g_ml_drop_kind.len() - 1
    while i >= mark {
        let dk: i64 = g_ml_drop_kind[i]
        if dk != 0 {
            if skip_sym <= 0 || g_ml_drop_sym[i] != skip_sym {
                ml_emit_drop_one_sym(mut m, dk, g_ml_drop_slot[i], g_ml_drop_sfn[i])
            }
        }
        i -= 1
    }
}

fn ml_null_local_drop_slot(mut m: MirMod, sym: i64) {
    if sym <= 0 || g_ml_terminated != 0 { return }
    var i: i64 = g_ml_drop_kind.len() - 1
    while i >= g_ml_drop_base {
        if g_ml_drop_sym[i] == sym && g_ml_drop_kind[i] != 0 {
            let dk: i64 = g_ml_drop_kind[i]
            if dk != LK_STACK_VEC && dk != LK_STACK_BYTES && dk != LK_STACK_FLAT_VEC {
                ml_store_slot(mut m, g_ml_drop_slot[i], MT_PTR, 0, ml_zero_val(mut m, MT_PTR, 0))
            }
            return
        }
        i -= 1
    }
}

fn ml_emit_copy_struct_clone(mut m: MirMod, ptr: i64, st: i64, stack_alloc: bool) -> i64 {
    if g_ml_terminated != 0 { return ptr }
    var size = g_ml_struct_size.get_or(st, 8)
    if size < 8 { size = 8 }
    let dst = if stack_alloc && size <= 256 {
        ml_alloc_slot(mut m, size, 8)
    } else {
        ml_emit_alloc_struct(mut m, size)
    }
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_MEMCPY, MT_VOID, 0, -1, dst, ml_ensure_ty(mut m, ptr, MT_PTR), ml_const_i64(mut m, size), 0)
    dst
}

fn ml_emit_arena_pops(mut m: MirMod, count: i64) {
    var ai: i64 = 0
    while ai < count {
        if g_ml_terminated != 0 { break }
        let _ = ml_emit_rt_call0(mut m, ML_RT_ARENA_POP, MT_VOID)
        ai += 1
    }
}

fn ml_emit_refined_check(mut m: MirMod, ty: i64, val: i64, kind: i64, mt: i64, sub: i64, st: i64, tk: i64, ve: i64, ft: i64, is_ref: i64) {
    if ty < 0 || g_n_kind[ty] != NK_TY_REFINED || g_ml_terminated != 0 { return }
    if g_chk_ran != 0 && g_refine_checked.contains(ty) && !g_refine_unproved.contains(ty) { return }
    let base_ty: i64 = g_n_i0[ty]
    if base_ty >= 0 && g_n_kind[base_ty] == NK_TY_REFINED {
        ml_emit_refined_check(mut m, base_ty, val, kind, mt, sub, st, tk, ve, ft, is_ref)
        if g_ml_terminated != 0 { return }
    }
    let pred: i64 = g_n_i1[ty]
    if pred < 0 { return }
    let bsym: i64 = g_n_sym0[ty]
    let lm = g_ml_loc_kind.len()
    let dm = g_ml_drop_kind.len()
    let rlk = if kind == LK_OWNED_STR { LK_STR } else { kind }
    let rslot = ml_value_slot(mut m, mt, sub)
    ml_store_slot(mut m, rslot, mt, sub, val)
    ml_loc_push_all_sym(bsym, rslot, rlk, mt, sub, st, tk, ve, is_ref)
    if ml_ftag_is_int(ft) {
        g_ml_loc_ftag[g_ml_loc_ftag.len() - 1] = ft
        if ft != FT_I64 { g_ml_fn_has_non_i64_loc = 1 }
    } else if mt == MT_F32 {
        g_ml_loc_ftag[g_ml_loc_ftag.len() - 1] = FT_F32
    }
    let cond = ml_emit_expr(mut m, pred)
    if g_ml_terminated == 0 {
        let ok_bb = mir_add_bb(mut m, g_ml_fid)
        let fail_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br(mut m, cond, ok_bb, fail_bb)
        ml_switch_bb(fail_bb)
        let msg = str.concat("refinement predicate failed for `", str.concat(sym_str(bsym), str.concat("` at ", ast_format_loc(g_n_start[ty]))))
        ml_emit_trap(mut m, "refinement_failed", msg)
        ml_switch_bb(ok_bb)
        ml_emit_drops_from_sym(mut m, dm, 0)
    }
    ml_drop_truncate(dm)
    ml_loc_truncate(lm)
}

fn ml_emit_ret_ok(mut m: MirMod, val: i64) {
    if g_ml_terminated != 0 { return }
    var rv: i64 = -1
    if g_ml_fn_ret_mty != MT_VOID {
        rv = ml_ensure_ty(mut m, val, g_ml_fn_ret_mty)
        if g_ml_fn_ret_lk == LK_SCALAR && ml_ftag_is_narrow(g_ml_fn_ret_ftag_cur) {
            rv = ml_narrow_int_checked(mut m, rv, g_ml_fn_ret_ftag_cur)
        }
    }
    if g_ml_fn_has_ens != 0 && g_ml_in_ens == 0 && g_ml_fn_ast >= 0 {
        g_ml_in_ens = 1
        let f = g_ml_fn_ast
        let rty: i64 = ml_unwrap_type_alias(g_n_i1[f])
        let rst = g_ml_fn_ret_stype.get_or(g_ml_fn_sym, 0)
        let rtk = g_ml_fn_ret_tkinds.get_or(g_ml_fn_sym, 0)
        let rve = g_ml_fn_ret_velem.get_or(g_ml_fn_sym, 0)
        if rty >= 0 && g_n_kind[rty] == NK_TY_REFINED && g_ml_fn_ret_mty != MT_VOID {
            let rsub = ml_lk_to_vsub(g_ml_fn_ret_lk)
            ml_emit_refined_check(mut m, rty, rv, g_ml_fn_ret_lk, g_ml_fn_ret_mty, rsub, rst, rtk, rve, g_ml_fn_ret_ftag_cur, g_ml_fn_ret_is_ref_cur)
        }
        if g_ml_terminated == 0 {
            let lm = g_ml_loc_kind.len()
            let dm = g_ml_drop_kind.len()
            if g_ml_fn_ret_mty != MT_VOID {
                let rlk = if g_ml_fn_ret_lk == LK_OWNED_STR { LK_STR } else { g_ml_fn_ret_lk }
                let rsub = ml_lk_to_vsub(rlk)
                let rslot = ml_value_slot(mut m, g_ml_fn_ret_mty, rsub)
                ml_store_slot(mut m, rslot, g_ml_fn_ret_mty, rsub, rv)
                ml_loc_push_all_sym(MS_RESULT, rslot, rlk, g_ml_fn_ret_mty, rsub, rst, rtk, rve, g_ml_fn_ret_is_ref_cur)
                if ml_ftag_is_int(g_ml_fn_ret_ftag_cur) {
                    g_ml_loc_ftag[g_ml_loc_ftag.len() - 1] = g_ml_fn_ret_ftag_cur
                    if g_ml_fn_ret_ftag_cur != FT_I64 { g_ml_fn_has_non_i64_loc = 1 }
                } else if g_ml_fn_ret_mty == MT_F32 {
                    g_ml_loc_ftag[g_ml_loc_ftag.len() - 1] = FT_F32
                }
            }
            let fcl = ast_clen(f)
            var ei: i64 = 0
            while ei < fcl && g_ml_terminated == 0 {
                let ch = ast_child(f, ei)
                if g_n_kind[ch] == NK_CLAUSE_ENS {
                    let cond = ml_emit_expr(mut m, g_n_i0[ch])
                    if g_ml_terminated == 0 {
                        let ok_bb = mir_add_bb(mut m, g_ml_fid)
                        let fail_bb = mir_add_bb(mut m, g_ml_fid)
                        ml_emit_br(mut m, cond, ok_bb, fail_bb)
                        ml_switch_bb(fail_bb)
                        let msg = str.concat("postcondition failed in `", str.concat(ast_str0(f), str.concat("` at ", ast_format_loc(g_n_start[ch]))))
                        ml_emit_trap(mut m, "postcondition_failed", msg)
                        ml_switch_bb(ok_bb)
                    }
                }
                ei += 1
            }
            if g_ml_terminated == 0 {
                ml_emit_drops_from_sym(mut m, dm, 0)
            }
            ml_drop_truncate(dm)
            ml_loc_truncate(lm)
        }
        g_ml_in_ens = 0
        if g_ml_terminated != 0 { return }
    }
    if g_ml_fn_throws != 0 {
        let g_ef = ml_error_flag(mut m)
        let z = ml_const_i64(mut m, 0)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, g_ef, z, -1, 0)
    }
    if g_ml_fn_ret_mty == MT_VOID {
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)
    } else {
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
        ml_emit_drops_from_sym(mut m, cdmark, 0)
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
    ml_emit_drops_from_sym(mut m, g_ml_drop_base, 0)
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

fn ml_tkinds_elem_lk(tks: str, idx: i64, def_val: i64) -> i64 {
    let n = str.len(tks)
    if n == 0 || idx < 0 { return def_val }
    var cur: i64 = 0
    var start: i64 = 0
    var depth: i64 = 0
    var i: i64 = 0
    while i <= n {
        let c = if i < n { str.byte_at(tks, i) } else { 44 }
        if c == 40 { depth += 1 }
        else if c == 41 { if depth > 0 { depth -= 1 } }
        else if c == 44 && depth == 0 {
            if cur == idx {
                var num_end = start
                while num_end < i {
                    let dc = str.byte_at(tks, num_end)
                    if dc < 48 || dc > 57 { break }
                    num_end += 1
                }
                if num_end > start {
                    return str.parse_i64_or(str.slice(tks, start, num_end), def_val)
                }
                return def_val
            }
            cur += 1
            start = i + 1
        }
        i += 1
    }
    def_val
}

fn ml_tkinds_elem_sub(tks: str, idx: i64) -> i64 {
    let n = str.len(tks)
    if n == 0 || idx < 0 { return 0 }
    var cur: i64 = 0
    var start: i64 = 0
    var depth: i64 = 0
    var i: i64 = 0
    while i <= n {
        let c = if i < n { str.byte_at(tks, i) } else { 44 }
        if c == 40 { depth += 1 }
        else if c == 41 { if depth > 0 { depth -= 1 } }
        else if c == 44 && depth == 0 {
            if cur == idx {
                var lp = start
                while lp < i && str.byte_at(tks, lp) != 40 { lp += 1 }
                if lp < i && i > lp + 1 && str.byte_at(tks, i - 1) == 41 {
                    return sym_intern_str(str.slice(tks, lp + 1, i - 1))
                }
                return 0
            }
            cur += 1
            start = i + 1
        }
        i += 1
    }
    0
}

fn ml_tkinds_elem_ft(tks: str, idx: i64) -> i64 {
    let n = str.len(tks)
    if n == 0 || idx < 0 { return FT_I64 }
    var cur: i64 = 0
    var start: i64 = 0
    var depth: i64 = 0
    var i: i64 = 0
    while i <= n {
        let c = if i < n { str.byte_at(tks, i) } else { 44 }
        if c == 40 { depth += 1 }
        else if c == 41 { if depth > 0 { depth -= 1 } }
        else if c == 44 && depth == 0 {
            if cur == idx {
                var hp = start
                while hp < i {
                    let b = str.byte_at(tks, hp)
                    if b == 40 { return FT_I64 }
                    if b == 35 {
                        var he = hp + 1
                        while he < i {
                            let dc = str.byte_at(tks, he)
                            if dc < 48 || dc > 57 { break }
                            he += 1
                        }
                        if he > hp + 1 {
                            let ft = str.parse_i64_or(str.slice(tks, hp + 1, he), FT_I64)
                            if ft >= FT_I64 && ft <= FT_U64 { return ft }
                        }
                        return FT_I64
                    }
                    hp += 1
                }
                return FT_I64
            }
            cur += 1
            start = i + 1
        }
        i += 1
    }
    FT_I64
}

fn ml_fn_tk_arity(tks: str) -> i64 {
    if !str.starts_with(tks, "fn:") { return -1 }
    let n = str.len(tks)
    var i: i64 = 3
    while i < n {
        let c = str.byte_at(tks, i)
        if c < 48 || c > 57 { break }
        i += 1
    }
    str.parse_i64_or(str.slice(tks, 3, i), 0)
}

fn ml_fn_tk_ret_lk(tks: str) -> i64 {
    if !str.starts_with(tks, "fn:") { return LK_SCALAR }
    let n = str.len(tks)
    var c1: i64 = 3
    while c1 < n && str.byte_at(tks, c1) != 58 { c1 += 1 }
    if c1 >= n { return LK_SCALAR }
    var c2 = c1 + 1
    while c2 < n {
        let c = str.byte_at(tks, c2)
        if c < 48 || c > 57 { break }
        c2 += 1
    }
    if c2 <= c1 + 1 { return LK_SCALAR }
    str.parse_i64_or(str.slice(tks, c1 + 1, c2), LK_SCALAR)
}

fn ml_fn_tk_ret_mty(tks: str) -> i64 {
    if !str.starts_with(tks, "fn:") { return MT_I64 }
    let n = str.len(tks)
    var colons: i64 = 0
    var start: i64 = 0
    var i: i64 = 0
    while i < n {
        if str.byte_at(tks, i) == 58 {
            colons += 1
            if colons == 3 { start = i + 1; break }
        }
        i += 1
    }
    if colons < 3 { return MT_I64 }
    var end = start
    while end < n {
        let c = str.byte_at(tks, end)
        if c < 48 || c > 57 { break }
        end += 1
    }
    if end <= start { return MT_I64 }
    str.parse_i64_or(str.slice(tks, start, end), MT_I64)
}

fn ml_fn_tk_ret_sub(tks: str) -> i64 {
    if !str.starts_with(tks, "fn:") { return 0 }
    let n = str.len(tks)
    var lp: i64 = 0
    while lp < n && str.byte_at(tks, lp) != 40 { lp += 1 }
    if lp >= n { return 0 }
    var depth: i64 = 0
    var rp = lp
    while rp < n {
        let c = str.byte_at(tks, rp)
        if c == 40 { depth += 1 }
        else if c == 41 {
            depth -= 1
            if depth == 0 { return sym_intern_str(str.slice(tks, lp + 1, rp)) }
        }
        rp += 1
    }
    0
}

fn ml_fn_tk_param_mty(tks: str, idx: i64) -> i64 {
    if !str.starts_with(tks, "fn:") || idx < 0 { return -1 }
    let n = str.len(tks)
    var depth: i64 = 0
    var semi: i64 = -1
    var i: i64 = 0
    while i < n {
        let c = str.byte_at(tks, i)
        if c == 40 { depth += 1 }
        else if c == 41 { if depth > 0 { depth -= 1 } }
        else if c == 59 && depth == 0 { semi = i; break }
        i += 1
    }
    if semi < 0 || semi + 1 >= n { return -1 }
    ml_csv_i64_at(str.slice(tks, semi + 1, n), idx, -1)
}

fn ml_encode_fn_tk_str(nargs: i64, ret_lk0: i64, ret_mty0: i64, ret_sub: i64, pmtys: Vec[i64]) -> i64 {
    let ret_lk = if ret_lk0 == LK_OWNED_STR { LK_STR } else { ret_lk0 }
    let ret_mty = if ret_mty0 == MT_VOID { MT_I64 } else { ret_mty0 }
    var sb = StringBuilder.with_capacity(32)
    sb.push_str("fn:")
    sb.push_i64(nargs)
    sb.push_byte(58)
    sb.push_i64(ret_lk)
    sb.push_byte(58)
    sb.push_i64(ret_mty)
    if ret_sub > 0 {
        sb.push_byte(40)
        sb.push_str(sym_str(ret_sub))
        sb.push_byte(41)
    }
    if pmtys.len() > 0 {
        sb.push_byte(59)
        var i: i64 = 0
        while i < pmtys.len() {
            if i > 0 { sb.push_byte(44) }
            sb.push_i64(pmtys[i])
            i += 1
        }
    }
    sym_intern_str(sb.finish())
}

fn ml_fn_param_mty_at_sym(fn_sym: i64, idx: i64) -> i64 {
    let off = g_ml_fn_pmty_off.get_or(fn_sym, -1)
    if off < 0 { return MT_I64 }
    let np = g_ml_fn_param_count.get_or(fn_sym, 0)
    if idx < 0 || idx >= np { return MT_I64 }
    g_ml_pmty_pool[off + idx]
}

fn ml_ftag_size(ft: i64) -> i64 {
    if ft == FT_U8 || ft == FT_I8 || ft == FT_BOOL { return 1 }
    if ft == FT_U16 || ft == FT_I16 { return 2 }
    if ft == FT_U32 || ft == FT_I32 || ft == FT_F32 { return 4 }
    8
}

fn ml_unwrap_type_alias(ty: i64) -> i64 {
    if ty < 0 || g_n_kind[ty] != NK_TY_PATH { return ty }
    var cur = ty
    var depth: i64 = 0
    while cur >= 0 && depth < 8 && g_n_kind[cur] == NK_TY_PATH {
        let last_sym: i64 = g_n_sym1[cur]
        if (sym_flags(last_sym) & (SYMF_PRIM_ANY | SYMF_SIMD)) != 0 { return cur }
        let full_sym: i64 = g_n_sym0[cur]
        let tmod: i64 = g_n_mod[cur]
        var nid: i64 = -1
        if full_sym != last_sym {
            let dot = sym_find_dot(full_sym)
            if dot > 0 {
                let target = mod_resolve_alias_sym(tmod, sym_prefix_sym(full_sym, dot))
                if target >= 0 { nid = mod_resolve_member_sym(target, last_sym) }
            }
        } else {
            nid = mod_resolve_local_sym(tmod, last_sym)
        }
        if nid >= 0 && g_n_kind[nid] == NK_TYPE_ALIAS && g_n_i0[nid] >= 0 {
            cur = g_n_i0[nid]
            depth += 1
        } else {
            break
        }
    }
    cur
}

fn ml_ftag_from_type_node(ty: i64) -> i64 {
    if ty < 0 { return FT_I64 }
    let t = ml_unwrap_type_alias(ty)
    let k: i64 = g_n_kind[t]
    if k == NK_TY_REFINED { return ml_ftag_from_type_node(g_n_i0[t]) }
    if k == NK_TY_PATH { return ml_ftag_from_sym(g_n_sym1[t]) }
    FT_I64
}

// Integer velem encoding: 0 = none (i64/non-flat), 1..10 = FT_*, <0 = -(st_sym)
fn ml_velem_is_struct(ve: i64) -> bool { ve < 0 }

fn ml_velem_struct_sym(ve: i64) -> i64 {
    if ve < 0 { return 0 - ve }
    0
}

fn ml_velem_ftag(ve: i64) -> i64 {
    if ve > 0 { return ve }
    FT_I64
}

fn ml_velem_size(ve: i64) -> i64 {
    if ve == 0 { return 8 }
    if ve < 0 {
        let sz = g_ml_struct_size.get_or(0 - ve, 8)
        if sz <= 0 { return 8 }
        return sz
    }
    ml_ftag_size(ve)
}

fn ml_velem_elem_lk(ve: i64) -> i64 {
    if ve == FT_F32 || ve == FT_F64 { return LK_FLOAT }
    if ve == FT_BOOL { return LK_BOOL }
    LK_SCALAR
}

fn ml_velem_from_name_in_sym(full_sym: i64, last_sym: i64, mid: i64) -> i64 {
    if last_sym <= 0 || last_sym == MS_I64 || last_sym == MS_ISIZE { return 0 }
    if last_sym == MS_U8 { return FT_U8 }
    if last_sym == MS_I8 { return FT_I8 }
    if last_sym == MS_U16 { return FT_U16 }
    if last_sym == MS_I16 { return FT_I16 }
    if last_sym == MS_U32 { return FT_U32 }
    if last_sym == MS_I32 { return FT_I32 }
    if last_sym == MS_U64 { return FT_U64 }
    if last_sym == MS_F32 { return FT_F32 }
    if last_sym == MS_F64 { return FT_F64 }
    if last_sym == MS_BOOL { return FT_BOOL }
    if ml_lk_from_sym(last_sym) != LK_SCALAR { return 0 }
    if full_sym != last_sym {
        let dot = sym_find_dot(full_sym)
        if dot > 0 {
            let tmod = mod_resolve_alias_sym(mid, sym_prefix_sym(full_sym, dot))
            if tmod >= 0 {
                let nid = mod_resolve_member_sym(tmod, last_sym)
                if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
                    return 0 - mod_mangle_sym(tmod, last_sym)
                }
            }
            return 0
        }
    }
    let nid = mod_resolve_local_sym(mid, last_sym)
    if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
        return 0 - mod_mangle_sym(g_res_mod, g_res_sym)
    }
    if g_ml_struct_flen.contains(last_sym) {
        return 0 - last_sym
    }
    0
}

fn ml_velem_from_type_in(ty: i64, mid: i64) -> i64 {
    if ty < 0 { return 0 }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_REF { return ml_velem_from_type_in(g_n_i1[ty], mid) }
    if k == NK_TY_REFINED { return ml_velem_from_type_in(g_n_i0[ty], mid) }
    if k == NK_TY_PATH && g_n_sym1[ty] == SYM_VEC && ast_clen(ty) > 0 {
        let arg = ast_child(ty, 0)
        if arg >= 0 && g_n_kind[arg] == NK_TY_PATH {
            return ml_velem_from_name_in_sym(g_n_sym0[arg], g_n_sym1[arg], mid)
        }
    }
    0
}

fn ml_velem_from_ctor_recv(recv: i64) -> i64 {
    if recv < 0 || g_n_kind[recv] != NK_INDEX { return 0 }
    let b: i64 = g_n_i0[recv]
    let arg: i64 = g_n_i1[recv]
    if b < 0 || g_n_kind[b] != NK_PATH || g_n_sym0[b] != SYM_VEC { return 0 }
    if arg < 0 { return 0 }
    let ak: i64 = g_n_kind[arg]
    if ak == NK_TY_PATH {
        return ml_velem_from_name_in_sym(g_n_sym0[arg], g_n_sym1[arg], g_ml_cur_mod)
    }
    if ak == NK_PATH {
        let sym: i64 = g_n_sym0[arg]
        return ml_velem_from_name_in_sym(sym, sym, g_ml_cur_mod)
    }
    if ak == NK_FIELD_ACCESS {
        let ab: i64 = g_n_i0[arg]
        let af: i64 = g_n_sym0[arg]
        if ab >= 0 && g_n_kind[ab] == NK_PATH {
            let full = sym_concat_dot(g_n_sym0[ab], af)
            return ml_velem_from_name_in_sym(full, af, g_ml_cur_mod)
        }
    }
    0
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
        if el >= 0 && g_n_kind[el] == NK_TY_PATH && g_n_sym1[el] == MS_U8 {
            return LK_BYTES
        }
        return LK_VEC
    }
    if k == NK_TY_PATH {
        let lsym: i64 = g_n_sym1[ty]
        if lsym == SYM_VEC && ast_clen(ty) > 0 {
            if ml_velem_from_type_in(ty, g_ml_cur_mod) != 0 { return LK_FLAT_VEC }
            return LK_VEC
        }
        let lk = ml_lk_from_sym(lsym)
        if lk != LK_SCALAR { return lk }
        if g_n_sym0[ty] == lsym {
            let nid = mod_resolve_local_sym(g_ml_cur_mod, lsym)
            if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
                return ml_lk_from_sym(g_res_sym)
            }
        }
    }
    LK_SCALAR
}

fn ml_encode_tuple_type_kinds(ty: i64) -> i64 {
    if ty < 0 { return 0 }
    var t = ty
    if g_n_kind[t] == NK_TY_REF { t = g_n_i1[t] }
    if t >= 0 && g_n_kind[t] == NK_TY_REFINED { t = g_n_i0[t] }
    if t < 0 { return 0 }
    let tk: i64 = g_n_kind[t]
    if tk == NK_TY_FN {
        let np = ast_clen(t)
        let rty: i64 = g_n_i0[t]
        let rlk = ml_infer_type_node_kind(rty)
        let rmt = ml_type_node_to_mty(rty)
        let rsub = ml_encode_tuple_type_kinds(rty)
        var pmtys = Vec[i64].with_capacity(np)
        var pi: i64 = 0
        while pi < np {
            var pmt = ml_type_node_to_mty(ast_child(t, pi))
            if pmt == MT_VOID { pmt = MT_I64 }
            pmtys.push(pmt)
            pi += 1
        }
        return ml_encode_fn_tk_str(np, rlk, rmt, rsub, pmtys)
    }
    if tk != NK_TY_TUPLE { return 0 }
    let n = ast_clen(t)
    if n == 0 { return 0 }
    var sb = StringBuilder.with_capacity(n * 8)
    var i: i64 = 0
    while i < n {
        if i > 0 { sb.push_byte(44) }
        let et = ast_child(t, i)
        var ek = ml_infer_type_node_kind(et)
        if ek == LK_OWNED_STR { ek = LK_STR }
        sb.push_i64(ek)
        if ek == LK_SCALAR {
            let eft = ml_ftag_from_type_node(et)
            if ml_ftag_is_int(eft) && eft != FT_I64 {
                sb.push_byte(35)
                sb.push_i64(eft)
                g_ml_any_non_i64_field = 1
            }
        }
        let sub_tk = ml_encode_tuple_type_kinds(et)
        if sub_tk > 0 {
            sb.push_byte(40)
            sb.push_str(sym_str(sub_tk))
            sb.push_byte(41)
        }
        i += 1
    }
    sym_intern_str(sb.finish())
}

fn ml_resolve_type_struct_in(ty: i64, mid: i64) -> i64 {
    if ty < 0 { return 0 }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_REF { return ml_resolve_type_struct_in(g_n_i1[ty], mid) }
    if k == NK_TY_REFINED { return ml_resolve_type_struct_in(g_n_i0[ty], mid) }
    if k == NK_TY_PATH {
        let full_sym: i64 = g_n_sym0[ty]
        let last_sym: i64 = g_n_sym1[ty]
        if ml_lk_from_sym(last_sym) != LK_SCALAR { return 0 }
        if (sym_flags(last_sym) & SYMF_PRIM_ANY) != 0 { return 0 }
        if full_sym != last_sym {
            let dot = sym_find_dot(full_sym)
            if dot > 0 {
                let tmod = mod_resolve_alias_sym(mid, sym_prefix_sym(full_sym, dot))
                if tmod >= 0 {
                    let nid = mod_resolve_member_sym(tmod, last_sym)
                    if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
                        return mod_mangle_sym(tmod, last_sym)
                    }
                }
            }
        } else {
            let nid = mod_resolve_local_sym(mid, last_sym)
            if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
                if ml_lk_from_sym(g_res_sym) != LK_SCALAR { return 0 }
                return mod_mangle_sym(g_res_mod, g_res_sym)
            }
        }
        if g_ml_struct_flen.contains(last_sym) { return last_sym }
    }
    0
}

fn ml_resolve_struct_lit_sym(e: i64) -> i64 {
    let ssym: i64 = g_n_sym0[e]
    let ms: i64 = g_n_sym1[e]
    if ms > 0 {
        let tmod = mod_resolve_alias_sym(g_ml_cur_mod, ms)
        if tmod >= 0 {
            let _ = mod_resolve_member_sym(tmod, ssym)
            return mod_mangle_sym(tmod, ssym)
        }
    }
    let nid = mod_resolve_local_sym(g_ml_cur_mod, ssym)
    if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
        return mod_mangle_sym(g_res_mod, g_res_sym)
    }
    ssym
}

// Resolves enum variant to its mangled enum SymId (0 if not found).
// Lookup key into g_ml_var_tag / g_ml_var_arity is ml_pack2(en_sym, v_sym).
fn ml_resolve_variant_en_sym(v_sym: i64, full_sym: i64) -> i64 {
    if full_sym != v_sym && full_sym > 0 {
        let full = sym_str(full_sym)
        let d1 = str.find(full, ".")
        if d1 > 0 {
            let seg0 = sym_intern_str(str.slice(full, 0, d1))
            let rest = str.slice(full, d1 + 1, str.len(full))
            let d2 = str.find(rest, ".")
            if d2 > 0 {
                let ename = sym_intern_str(str.slice(rest, 0, d2))
                let tmod = mod_resolve_alias_sym(g_ml_cur_mod, seg0)
                if tmod >= 0 {
                    let en_sym = mod_mangle_sym(tmod, ename)
                    if g_ml_var_tag.contains(ml_pack2(en_sym, v_sym)) { return en_sym }
                }
            } else {
                let en_nid = mod_resolve_local_sym(g_ml_cur_mod, seg0)
                if en_nid >= 0 && g_n_kind[en_nid] == NK_ENUM {
                    let en_sym = mod_mangle_sym(g_res_mod, g_res_sym)
                    if g_ml_var_tag.contains(ml_pack2(en_sym, v_sym)) { return en_sym }
                }
            }
        }
    }
    let en_nid = mod_resolve_variant_sym(g_ml_cur_mod, v_sym)
    if en_nid >= 0 {
        let en_sym = mod_mangle_sym(g_n_mod[en_nid], g_n_sym0[en_nid])
        if g_ml_var_tag.contains(ml_pack2(en_sym, v_sym)) { return en_sym }
    }
    let fb = g_ml_var_fb_enum.get_or(v_sym, 0)
    if fb > 0 && g_ml_var_tag.contains(ml_pack2(fb, v_sym)) { return fb }
    0
}

fn ml_resolve_pat_const_sym(full_sym: i64, v_sym: i64) -> i64 {
    if full_sym <= 0 || full_sym == v_sym { return 0 }
    let full = sym_str(full_sym)
    let d1 = str.find(full, ".")
    if d1 <= 0 { return 0 }
    let rest = str.slice(full, d1 + 1, str.len(full))
    if str.find(rest, ".") >= 0 { return 0 }
    let tmod = mod_resolve_alias_sym(g_ml_cur_mod, sym_intern_str(str.slice(full, 0, d1)))
    if tmod < 0 { return 0 }
    let nid = mod_resolve_member_sym(tmod, v_sym)
    if nid >= 0 && g_n_kind[nid] == NK_CONST { return mod_mangle_sym(tmod, v_sym) }
    0
}

fn ml_eval_sizeof_or_alignof(arg_e: i64, want_align: bool) -> i64 {
    if arg_e < 0 { return 8 }
    let k: i64 = g_n_kind[arg_e]
    var full_sym: i64 = 0
    var last_sym: i64 = 0
    if k == NK_PATH {
        full_sym = g_n_sym0[arg_e]
        last_sym = full_sym
    } else if k == NK_FIELD_ACCESS {
        let ab: i64 = g_n_i0[arg_e]
        last_sym = g_n_sym0[arg_e]
        if ab >= 0 && g_n_kind[ab] == NK_PATH {
            full_sym = sym_concat_dot(g_n_sym0[ab], last_sym)
        }
    }
    if last_sym <= 0 { return 8 }
    if last_sym == MS_U8 || last_sym == MS_I8 || last_sym == MS_BOOL { return 1 }
    if last_sym == MS_U16 || last_sym == MS_I16 { return 2 }
    if last_sym == MS_U32 || last_sym == MS_I32 || last_sym == MS_F32 || last_sym == MS_CHAR { return 4 }
    if last_sym == MS_U64 || last_sym == MS_I64 || last_sym == MS_F64 || last_sym == MS_USIZE || last_sym == MS_ISIZE || last_sym == SYM_STR { return 8 }
    let sk = ml_simd_lk_from_sym(last_sym)
    if lk_is_simd_vec(sk) { return lk_simd_byte_width(sk) }
    if last_sym == SYM_VEC || last_sym == SYM_BYTES {
        if want_align { return 8 }
        return 24
    }
    var ms: i64 = 0
    if full_sym != last_sym && full_sym > 0 {
        let dot = sym_find_dot(full_sym)
        if dot > 0 {
            let tmod = mod_resolve_alias_sym(g_ml_cur_mod, sym_prefix_sym(full_sym, dot))
            if tmod >= 0 {
                let nid = mod_resolve_member_sym(tmod, last_sym)
                if nid >= 0 && g_n_kind[nid] == NK_STRUCT { ms = mod_mangle_sym(tmod, last_sym) }
            }
        }
    } else {
        let nid = mod_resolve_local_sym(g_ml_cur_mod, last_sym)
        if nid >= 0 && g_n_kind[nid] == NK_STRUCT { ms = mod_mangle_sym(g_res_mod, g_res_sym) }
    }
    if ms <= 0 && g_ml_struct_size.contains(last_sym) { ms = last_sym }
    if ms > 0 {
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
        let nid = mod_resolve_local_sym(g_ml_cur_mod, g_n_sym0[e])
        if nid >= 0 && g_n_kind[nid] == NK_CONST {
            let ms = mod_mangle_sym(g_res_mod, g_res_sym)
            return !g_ml_const_str_sym.contains(ms) && !g_ml_const_str_idx.contains(ms)
        }
        return false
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

fn ml_ce_narrow(v: i64, ft: i64) -> i64 {
    if ft == FT_U8 { return v & 0xFF }
    if ft == FT_I8 { return (v << 56) >> 56 }
    if ft == FT_U16 { return v & 0xFFFF }
    if ft == FT_I16 { return (v << 48) >> 48 }
    if ft == FT_U32 { return v & 0xFFFFFFFF }
    if ft == FT_I32 { return (v << 32) >> 32 }
    v
}

fn ml_ce_str_put(s: str) -> i64 {
    let idx = g_ml_const_str_pool.len()
    g_ml_const_str_pool.push(s)
    idx
}

fn ml_ce_u64_to_f64(v: i64) -> f64 {
    if v >= 0 { return v as f64 }
    let half = bits.lshr(v, 1) | (v & 1)
    let fh = half as f64
    fh + fh
}

fn ml_ce_f64_to_u64(f: f64) -> i64 {
    if f >= 9223372036854775808.0 {
        return ((f - 9223372036854775808.0) as i64) | (-9223372036854775807 - 1)
    }
    f as i64
}

fn ml_ce_combine_ftag(op: i64, lft: i64, rft: i64, le: i64, re: i64) -> i64 {
    if op == BOP_SHL || op == BOP_SHR { return lft }
    if lft == rft { return lft }
    if lft != FT_I64 && re >= 0 && g_n_kind[re] == NK_LIT_INT && g_n_sym1[re] == 0 {
        if lft == FT_U64 || !ml_ftag_is_unsigned(lft) || g_n_i0[re] >= 0 { return lft }
    }
    if rft != FT_I64 && le >= 0 && g_n_kind[le] == NK_LIT_INT && g_n_sym1[le] == 0 {
        if rft == FT_U64 || !ml_ftag_is_unsigned(rft) || g_n_i0[le] >= 0 { return rft }
    }
    if lft == FT_U64 || rft == FT_U64 { return FT_U64 }
    if ml_ftag_is_unsigned(lft) && ml_ftag_is_unsigned(rft) { return FT_U64 }
    FT_I64
}

fn ml_ce_fail(msg: str) {
    g_ce_kind = CE_ERR
    g_ce_val = 0
    g_ce_ftag = FT_I64
    if str.len(g_ce_err_msg) == 0 { g_ce_err_msg = str.concat(msg, "") }
}

fn ml_ce_eval_const_decl(ms: i64, nid: i64, depth: i64) {
    if g_ml_const_str_sym.contains(ms) {
        let lit = g_ml_const_str_sym.get_or(ms, -1)
        g_ce_kind = CE_STR
        g_ce_val = ml_ce_str_put(ast_str0(lit))
        g_ce_ftag = FT_I64
        return
    }
    if g_ml_const_str_idx.contains(ms) {
        g_ce_kind = CE_STR
        g_ce_val = g_ml_const_str_idx.get_or(ms, 0)
        g_ce_ftag = FT_I64
        return
    }
    if g_ml_const_kind.contains(ms) {
        g_ce_kind = g_ml_const_kind.get_or(ms, CE_INT)
        g_ce_val = g_ml_const_i64.get_or(ms, 0)
        g_ce_ftag = g_ml_const_ftag.get_or(ms, FT_I64)
        return
    }
    if g_ml_const_visiting.contains(ms) {
        ml_ce_fail("cyclic constant definition")
        return
    }
    g_ml_const_visiting.insert(ms, 1)
    let saved_mod = g_ml_cur_mod
    let saved_ret = g_ce_ret
    let saved_brk = g_ce_brk
    g_ml_cur_mod = g_n_mod[nid]
    g_ce_ret = 0
    g_ce_brk = 0
    let init = g_n_i1[nid]
    ml_ce_eval(init, depth + 1)
    g_ml_cur_mod = saved_mod
    g_ce_ret = saved_ret
    g_ce_brk = saved_brk
    let _ = g_ml_const_visiting.remove(ms)
    if g_ce_kind == CE_ERR { return }
    let decl_ty = g_n_i0[nid]
    let decl_lk = ml_infer_type_node_kind(decl_ty)
    if g_ce_kind == CE_STR {
        g_ml_const_str_idx.insert(ms, g_ce_val)
        g_ml_const_kind.insert(ms, CE_STR)
        return
    }
    if decl_lk == LK_FLOAT && g_ce_kind == CE_INT {
        g_ce_kind = CE_FLOAT
        g_ce_ftag = FT_I64
    } else if decl_lk == LK_BOOL && g_ce_kind == CE_INT {
        g_ce_val = if g_ce_val != 0 { 1 } else { 0 }
        g_ce_kind = CE_BOOL
        g_ce_ftag = FT_I64
    } else if decl_lk == LK_SCALAR && g_ce_kind == CE_INT {
        let dft = ml_ftag_from_type_node(decl_ty)
        if decl_ty >= 0 && ml_ftag_is_int(dft) {
            g_ce_ftag = dft
            g_ce_val = ml_ce_narrow(g_ce_val, dft)
        }
        if g_ce_ftag != FT_I64 { g_ml_const_ftag.insert(ms, g_ce_ftag) }
    }
    g_ml_const_i64.insert(ms, g_ce_val)
    g_ml_const_kind.insert(ms, g_ce_kind)
}

fn ml_ce_call_fn(fn_node: i64, call_e: i64, depth: i64) {
    if fn_node < 0 || g_n_kind[fn_node] != NK_FN { ml_ce_fail("unknown function in constant expression"); return }
    let body: i64 = g_n_i2[fn_node]
    if body < 0 { ml_ce_fail("cannot call extern or bodyless function at compile time"); return }
    if g_n_i3[fn_node] >= 0 { ml_ce_fail("cannot call throwing function at compile time"); return }
    let fcl = ast_clen(fn_node)
    var np: i64 = 0
    var fi: i64 = 0
    while fi < fcl {
        let ch = ast_child(fn_node, fi)
        let ck: i64 = g_n_kind[ch]
        if ck == NK_CLAUSE_EFF { ml_ce_fail("cannot call effectful function at compile time"); return }
        if ck == NK_PARAM { np += 1 }
        fi += 1
    }
    let nargs = ast_clen(call_e)
    if nargs != np { ml_ce_fail("argument count mismatch in constant call"); return }
    var ak = Vec[i64].with_capacity(nargs)
    var av = Vec[i64].with_capacity(nargs)
    var aft = Vec[i64].with_capacity(nargs)
    var ai: i64 = 0
    while ai < nargs {
        ml_ce_eval(g_n_i0[ast_child(call_e, ai)], depth + 1)
        if g_ce_kind == CE_ERR { return }
        ak.push(g_ce_kind)
        av.push(g_ce_val)
        aft.push(g_ce_ftag)
        ai += 1
    }
    let vmark = g_ce_var_sym.len()
    ai = 0
    fi = 0
    while fi < fcl && ai < nargs {
        let ch = ast_child(fn_node, fi)
        if g_n_kind[ch] == NK_PARAM {
            var pk = ak[ai]
            var pv = av[ai]
            var pft = aft[ai]
            let pty = g_n_i1[ch]
            if ml_infer_type_node_kind(pty) == LK_FLOAT && pk == CE_INT {
                pv = math.f64_to_bits(if pft == FT_U64 { ml_ce_u64_to_f64(pv) } else { pv as f64 })
                pk = CE_FLOAT
                pft = FT_I64
            } else if pk == CE_INT {
                let dft = ml_ftag_from_type_node(pty)
                if pty >= 0 && ml_ftag_is_int(dft) {
                    pft = dft
                    pv = ml_ce_narrow(pv, pft)
                }
            }
            g_ce_var_sym.push(g_n_sym0[ch])
            g_ce_var_kind.push(pk)
            g_ce_var_val.push(pv)
            g_ce_var_ftag.push(pft)
            ai += 1
        }
        fi += 1
    }
    let saved_mod = g_ml_cur_mod
    let saved_ret = g_ce_ret
    let saved_brk = g_ce_brk
    g_ml_cur_mod = g_n_mod[fn_node]
    g_ce_ret = 0
    g_ce_brk = 0
    ml_ce_eval(body, depth + 1)
    g_ml_cur_mod = saved_mod
    g_ce_ret = saved_ret
    g_ce_brk = saved_brk
    g_ce_var_sym.set_len(vmark)
    g_ce_var_kind.set_len(vmark)
    g_ce_var_val.set_len(vmark)
    g_ce_var_ftag.set_len(vmark)
    if g_ce_kind != CE_ERR {
        let rty = g_n_i1[fn_node]
        if ml_infer_type_node_kind(rty) == LK_FLOAT && g_ce_kind == CE_INT {
            g_ce_val = math.f64_to_bits(if g_ce_ftag == FT_U64 { ml_ce_u64_to_f64(g_ce_val) } else { g_ce_val as f64 })
            g_ce_kind = CE_FLOAT
            g_ce_ftag = FT_I64
        } else if g_ce_kind == CE_INT {
            let rft = ml_ftag_from_type_node(rty)
            if rty >= 0 && ml_ftag_is_int(rft) {
                g_ce_ftag = rft
                g_ce_val = ml_ce_narrow(g_ce_val, rft)
            }
        }
    }
}

fn ml_ce_eval(e: i64, depth: i64) {
    if e < 0 { g_ce_kind = CE_INT; g_ce_val = 0; g_ce_ftag = FT_I64; return }
    g_ce_steps += 1
    if g_ce_steps > 100000 || depth > 64 {
        ml_ce_fail("compile-time evaluation exceeded step or recursion limit")
        return
    }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT || k == NK_LIT_CHAR || k == NK_LIT_BYTE {
        g_ce_kind = CE_INT
        var ft: i64 = FT_I64
        if k == NK_LIT_INT {
            let sf: i64 = g_n_sym1[e]
            if sf > 0 {
                let sft = ml_ftag_from_sym(sf)
                if ml_ftag_is_int(sft) { ft = sft }
            }
        }
        g_ce_ftag = ft
        g_ce_val = ml_ce_narrow(g_n_i0[e], ft)
        return
    }
    if k == NK_LIT_BOOL {
        g_ce_kind = CE_BOOL
        g_ce_val = g_n_i0[e]
        g_ce_ftag = FT_I64
        return
    }
    if k == NK_LIT_FLOAT {
        g_ce_kind = CE_FLOAT
        g_ce_val = g_n_i0[e]
        g_ce_ftag = FT_I64
        return
    }
    if k == NK_LIT_STR || k == NK_LIT_CSTR {
        g_ce_kind = CE_STR
        g_ce_val = ml_ce_str_put(ast_str0(e))
        g_ce_ftag = FT_I64
        return
    }
    if k == NK_COMPTIME {
        ml_ce_eval(g_n_i0[e], depth + 1)
        return
    }
    if k == NK_BLOCK {
        g_ce_kind = CE_INT
        g_ce_val = 0
        g_ce_ftag = FT_I64
        let vmark = g_ce_var_sym.len()
        let ns = ast_clen(e)
        var i: i64 = 0
        while i < ns {
            let st = ast_child(e, i)
            let sk: i64 = g_n_kind[st]
            if sk == NK_STMT_EXPR {
                ml_ce_eval(g_n_i0[st], depth + 1)
            } else if sk == NK_STMT_LET || sk == NK_STMT_VAR {
                ml_ce_eval(g_n_i1[st], depth + 1)
                if g_ce_kind != CE_ERR {
                    var vk = g_ce_kind
                    var vv = g_ce_val
                    var vft = g_ce_ftag
                    let ty = g_n_i0[st]
                    if ml_infer_type_node_kind(ty) == LK_FLOAT && vk == CE_INT {
                        vv = math.f64_to_bits(if vft == FT_U64 { ml_ce_u64_to_f64(vv) } else { vv as f64 })
                        vk = CE_FLOAT
                        vft = FT_I64
                    } else if vk == CE_INT {
                        let dft = ml_ftag_from_type_node(ty)
                        if ty >= 0 && ml_ftag_is_int(dft) {
                            vft = dft
                            vv = ml_ce_narrow(vv, vft)
                        }
                    }
                    g_ce_var_sym.push(g_n_sym0[st])
                    g_ce_var_kind.push(vk)
                    g_ce_var_val.push(vv)
                    g_ce_var_ftag.push(vft)
                }
            } else {
                ml_ce_fail("unsupported statement in constant block")
            }
            if g_ce_kind == CE_ERR || g_ce_ret != 0 || g_ce_brk != 0 { break }
            i += 1
        }
        if g_ce_kind != CE_ERR && g_ce_ret == 0 && g_ce_brk == 0 {
            let tail: i64 = g_n_i0[e]
            if tail >= 0 { ml_ce_eval(tail, depth + 1) }
            else { g_ce_kind = CE_INT; g_ce_val = 0; g_ce_ftag = FT_I64 }
        }
        g_ce_var_sym.set_len(vmark)
        g_ce_var_kind.set_len(vmark)
        g_ce_var_val.set_len(vmark)
        g_ce_var_ftag.set_len(vmark)
        return
    }
    if k == NK_RETURN {
        let rv: i64 = g_n_i0[e]
        if rv >= 0 { ml_ce_eval(rv, depth + 1) } else { g_ce_kind = CE_INT; g_ce_val = 0; g_ce_ftag = FT_I64 }
        if g_ce_kind != CE_ERR { g_ce_ret = 1 }
        return
    }
    if k == NK_BREAK {
        g_ce_brk = 1
        g_ce_kind = CE_INT
        g_ce_val = 0
        g_ce_ftag = FT_I64
        return
    }
    if k == NK_CONTINUE {
        g_ce_brk = 2
        g_ce_kind = CE_INT
        g_ce_val = 0
        g_ce_ftag = FT_I64
        return
    }
    if k == NK_IF {
        ml_ce_eval(g_n_i0[e], depth + 1)
        if g_ce_kind == CE_ERR { return }
        if g_ce_val != 0 {
            ml_ce_eval(g_n_i1[e], depth + 1)
        } else if g_n_i2[e] >= 0 {
            ml_ce_eval(g_n_i2[e], depth + 1)
        } else {
            g_ce_kind = CE_INT
            g_ce_val = 0
            g_ce_ftag = FT_I64
        }
        return
    }
    if k == NK_WHILE {
        while true {
            ml_ce_eval(g_n_i0[e], depth + 1)
            if g_ce_kind == CE_ERR { return }
            if g_ce_val == 0 { break }
            ml_ce_eval(g_n_i1[e], depth + 1)
            if g_ce_kind == CE_ERR || g_ce_ret != 0 { return }
            if g_ce_brk == 1 { g_ce_brk = 0; break }
            if g_ce_brk == 2 { g_ce_brk = 0 }
        }
        g_ce_kind = CE_INT
        g_ce_val = 0
        g_ce_ftag = FT_I64
        return
    }
    if k == NK_ASSIGN {
        let aop: i64 = g_n_i0[e]
        let tgt: i64 = g_n_i1[e]
        if tgt < 0 || g_n_kind[tgt] != NK_PATH { ml_ce_fail("unsupported assignment target in constant expression"); return }
        let tsym: i64 = g_n_sym0[tgt]
        var vi: i64 = g_ce_var_sym.len() - 1
        while vi >= 0 {
            if g_ce_var_sym[vi] == tsym { break }
            vi -= 1
        }
        if vi < 0 { ml_ce_fail("cannot mutate non-local variable at compile time"); return }
        ml_ce_eval(g_n_i2[e], depth + 1)
        if g_ce_kind == CE_ERR { return }
        let rk = g_ce_kind
        let rv = g_ce_val
        let vft: i64 = g_ce_var_ftag[vi]
        if aop == AOP_ASSIGN {
            g_ce_var_kind[vi] = rk
            g_ce_var_val[vi] = if rk == CE_INT { ml_ce_narrow(rv, vft) } else { rv }
            g_ce_kind = CE_INT
            g_ce_val = 0
            g_ce_ftag = FT_I64
            return
        }
        let lk = g_ce_var_kind[vi]
        let lv = g_ce_var_val[vi]
        if lk == CE_FLOAT || rk == CE_FLOAT {
            let lf = if lk == CE_FLOAT { math.f64_from_bits(lv) } else if vft == FT_U64 { ml_ce_u64_to_f64(lv) } else { lv as f64 }
            let rf = if rk == CE_FLOAT { math.f64_from_bits(rv) } else if g_ce_ftag == FT_U64 { ml_ce_u64_to_f64(rv) } else { rv as f64 }
            var rf_out = lf
            if aop == AOP_ADD { rf_out = lf + rf }
            else if aop == AOP_SUB { rf_out = lf - rf }
            else if aop == AOP_MUL { rf_out = lf * rf }
            else if aop == AOP_DIV { rf_out = lf / rf }
            else { ml_ce_fail("unsupported float compound assignment at compile time"); return }
            g_ce_var_kind[vi] = CE_FLOAT
            g_ce_var_val[vi] = math.f64_to_bits(rf_out)
        } else if lk == CE_INT && rk == CE_INT {
            let is_u = ml_ftag_is_unsigned(vft)
            let i64_min: i64 = -9223372036854775807 - 1
            var res = lv
            if aop == AOP_ADD { res = bits.add_wrap(lv, rv) }
            else if aop == AOP_SUB { res = bits.sub_wrap(lv, rv) }
            else if aop == AOP_MUL { res = bits.mul_wrap(lv, rv) }
            else if aop == AOP_DIV {
                if rv == 0 { ml_ce_fail("division by zero in constant expression"); return }
                res = if is_u { bits.udiv(lv, rv) } else if lv == i64_min && rv == -1 { i64_min } else { lv / rv }
            } else if aop == AOP_MOD {
                if rv == 0 { ml_ce_fail("remainder by zero in constant expression"); return }
                res = if is_u { bits.urem(lv, rv) } else if lv == i64_min && rv == -1 { 0 } else { lv % rv }
            } else if aop == AOP_BITAND { res = lv & rv }
            else if aop == AOP_BITOR { res = lv | rv }
            else if aop == AOP_BITXOR { res = lv ^ rv }
            else if aop == AOP_SHL { res = lv << (rv & 63) }
            else if aop == AOP_SHR { res = if is_u { bits.lshr(lv, rv & 63) } else { lv >> (rv & 63) } }
            else { ml_ce_fail("unsupported compound assignment at compile time"); return }
            g_ce_var_val[vi] = ml_ce_narrow(res, vft)
        } else {
            ml_ce_fail("type mismatch in constant compound assignment")
            return
        }
        g_ce_kind = CE_INT
        g_ce_val = 0
        g_ce_ftag = FT_I64
        return
    }
    if k == NK_PATH {
        let sym: i64 = g_n_sym0[e]
        var vi: i64 = g_ce_var_sym.len() - 1
        while vi >= 0 {
            if g_ce_var_sym[vi] == sym {
                g_ce_kind = g_ce_var_kind[vi]
                g_ce_val = g_ce_var_val[vi]
                g_ce_ftag = g_ce_var_ftag[vi]
                return
            }
            vi -= 1
        }
        let nid = mod_resolve_local_sym(g_ml_cur_mod, sym)
        if nid >= 0 && g_n_kind[nid] == NK_CONST {
            ml_ce_eval_const_decl(mod_mangle_sym(g_res_mod, g_res_sym), nid, depth + 1)
            return
        }
        if g_ml_const_i64.contains(sym) {
            g_ce_kind = g_ml_const_kind.get_or(sym, CE_INT)
            g_ce_val = g_ml_const_i64.get_or(sym, 0)
            g_ce_ftag = g_ml_const_ftag.get_or(sym, FT_I64)
            return
        }
        ml_ce_fail(str.concat("non-constant identifier `", str.concat(sym_str(sym), "`")))
        return
    }
    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fsym: i64 = g_n_sym0[e]
        if base >= 0 && g_n_kind[base] == NK_PATH {
            let tmod = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[base])
            if tmod >= 0 {
                let nid = mod_resolve_member_sym(tmod, fsym)
                if nid >= 0 && g_n_kind[nid] == NK_CONST {
                    ml_ce_eval_const_decl(mod_mangle_sym(tmod, fsym), nid, depth + 1)
                    return
                }
            }
        }
        ml_ce_fail("unsupported field access in constant expression")
        return
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let csym: i64 = g_n_sym0[cal]
            if ast_clen(e) >= 1 && (csym == SYM_SIZEOF || csym == SYM_ALIGNOF) {
                g_ce_kind = CE_INT
                g_ce_val = ml_eval_sizeof_or_alignof(g_n_i0[ast_child(e, 0)], csym == SYM_ALIGNOF)
                g_ce_ftag = FT_I64
                return
            }
            let nid = mod_resolve_local_sym(g_ml_cur_mod, csym)
            if nid >= 0 && g_n_kind[nid] == NK_FN {
                ml_ce_call_fn(nid, e, depth + 1)
                return
            }
        }
        ml_ce_fail("unsupported call in constant expression")
        return
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let msym: i64 = g_n_sym0[e]
        if r >= 0 && g_n_kind[r] == NK_PATH {
            let tmod = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[r])
            if tmod >= 0 {
                let nid = mod_resolve_member_sym(tmod, msym)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    ml_ce_call_fn(nid, e, depth + 1)
                    return
                }
            }
        }
        ml_ce_fail("unsupported method call in constant expression")
        return
    }
    if k == NK_CAST {
        ml_ce_eval(g_n_i0[e], depth + 1)
        if g_ce_kind == CE_ERR { return }
        let src_ft = g_ce_ftag
        let dst_ty = g_n_i1[e]
        let dk = ml_infer_type_node_kind(dst_ty)
        let dft = ml_ftag_from_type_node(dst_ty)
        if dk == LK_FLOAT {
            if g_ce_kind == CE_INT {
                let fv = if src_ft == FT_U64 { ml_ce_u64_to_f64(g_ce_val) } else { g_ce_val as f64 }
                g_ce_val = math.f64_to_bits(fv)
                g_ce_kind = CE_FLOAT
            }
            g_ce_ftag = FT_I64
            return
        }
        if dk == LK_BOOL {
            g_ce_val = if g_ce_val != 0 { 1 } else { 0 }
            g_ce_kind = CE_BOOL
            g_ce_ftag = FT_I64
            return
        }
        if g_ce_kind == CE_FLOAT {
            let fv = math.f64_from_bits(g_ce_val)
            g_ce_val = if dft == FT_U64 { ml_ce_f64_to_u64(fv) } else { fv as i64 }
            g_ce_kind = CE_INT
        } else if g_ce_kind == CE_BOOL {
            g_ce_kind = CE_INT
        }
        if g_ce_kind == CE_INT {
            g_ce_ftag = if ml_ftag_is_int(dft) { dft } else { FT_I64 }
            g_ce_val = ml_ce_narrow(g_ce_val, g_ce_ftag)
        }
        return
    }
    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        ml_ce_eval(g_n_i1[e], depth + 1)
        if g_ce_kind == CE_ERR { return }
        if op == UOP_NEG {
            if g_ce_kind == CE_FLOAT {
                g_ce_val = math.f64_to_bits(0.0 - math.f64_from_bits(g_ce_val))
            } else if g_ce_kind == CE_INT {
                g_ce_val = ml_ce_narrow(bits.sub_wrap(0, g_ce_val), g_ce_ftag)
            } else {
                ml_ce_fail("unsupported unary `-` in constant expression")
            }
            return
        }
        if op == UOP_BITNOT {
            if g_ce_kind == CE_INT { g_ce_val = ml_ce_narrow(~g_ce_val, g_ce_ftag); return }
            ml_ce_fail("unsupported unary `~` in constant expression")
            return
        }
        if op == UOP_NOT {
            if g_ce_kind == CE_BOOL || g_ce_kind == CE_INT {
                g_ce_kind = CE_BOOL
                g_ce_val = if g_ce_val == 0 { 1 } else { 0 }
                g_ce_ftag = FT_I64
                return
            }
            ml_ce_fail("unsupported unary `!` in constant expression")
            return
        }
        return
    }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        if op == BOP_AND {
            ml_ce_eval(g_n_i1[e], depth + 1)
            if g_ce_kind == CE_ERR { return }
            if g_ce_val == 0 { g_ce_kind = CE_BOOL; g_ce_val = 0; g_ce_ftag = FT_I64; return }
            ml_ce_eval(g_n_i2[e], depth + 1)
            if g_ce_kind == CE_ERR { return }
            g_ce_kind = CE_BOOL
            g_ce_val = if g_ce_val != 0 { 1 } else { 0 }
            g_ce_ftag = FT_I64
            return
        }
        if op == BOP_OR {
            ml_ce_eval(g_n_i1[e], depth + 1)
            if g_ce_kind == CE_ERR { return }
            if g_ce_val != 0 { g_ce_kind = CE_BOOL; g_ce_val = 1; g_ce_ftag = FT_I64; return }
            ml_ce_eval(g_n_i2[e], depth + 1)
            if g_ce_kind == CE_ERR { return }
            g_ce_kind = CE_BOOL
            g_ce_val = if g_ce_val != 0 { 1 } else { 0 }
            g_ce_ftag = FT_I64
            return
        }
        let le: i64 = g_n_i1[e]
        let re: i64 = g_n_i2[e]
        ml_ce_eval(le, depth + 1)
        if g_ce_kind == CE_ERR { return }
        let lk = g_ce_kind
        let lv = g_ce_val
        let lft = g_ce_ftag
        ml_ce_eval(re, depth + 1)
        if g_ce_kind == CE_ERR { return }
        let rk = g_ce_kind
        let rv = g_ce_val
        let rft = g_ce_ftag
        if lk == CE_STR && rk == CE_STR {
            let ls = g_ml_const_str_pool.get(lv)
            let rs = g_ml_const_str_pool.get(rv)
            g_ce_ftag = FT_I64
            if op == BOP_ADD {
                g_ce_kind = CE_STR
                g_ce_val = ml_ce_str_put(str.concat(ls, rs))
                return
            }
            if op >= BOP_EQ && op <= BOP_GE {
                let c = str.cmp(ls, rs)
                var sat = false
                if op == BOP_EQ { sat = c == 0 }
                else if op == BOP_NE { sat = c != 0 }
                else if op == BOP_LT { sat = c < 0 }
                else if op == BOP_LE { sat = c <= 0 }
                else if op == BOP_GT { sat = c > 0 }
                else if op == BOP_GE { sat = c >= 0 }
                g_ce_kind = CE_BOOL
                g_ce_val = if sat { 1 } else { 0 }
                return
            }
            ml_ce_fail("unsupported string operator in constant expression")
            return
        }
        if lk == CE_FLOAT || rk == CE_FLOAT {
            let lf = if lk == CE_FLOAT { math.f64_from_bits(lv) } else if lft == FT_U64 { ml_ce_u64_to_f64(lv) } else { lv as f64 }
            let rf = if rk == CE_FLOAT { math.f64_from_bits(rv) } else if rft == FT_U64 { ml_ce_u64_to_f64(rv) } else { rv as f64 }
            g_ce_ftag = FT_I64
            if op == BOP_ADD { g_ce_kind = CE_FLOAT; g_ce_val = math.f64_to_bits(lf + rf); return }
            if op == BOP_SUB { g_ce_kind = CE_FLOAT; g_ce_val = math.f64_to_bits(lf - rf); return }
            if op == BOP_MUL { g_ce_kind = CE_FLOAT; g_ce_val = math.f64_to_bits(lf * rf); return }
            if op == BOP_DIV { g_ce_kind = CE_FLOAT; g_ce_val = math.f64_to_bits(lf / rf); return }
            if op >= BOP_EQ && op <= BOP_GE {
                var sat = false
                if op == BOP_EQ { sat = lf == rf }
                else if op == BOP_NE { sat = lf != rf }
                else if op == BOP_LT { sat = lf < rf }
                else if op == BOP_LE { sat = lf <= rf }
                else if op == BOP_GT { sat = lf > rf }
                else if op == BOP_GE { sat = lf >= rf }
                g_ce_kind = CE_BOOL
                g_ce_val = if sat { 1 } else { 0 }
                return
            }
            ml_ce_fail("unsupported float operator in constant expression")
            return
        }
        if (lk == CE_INT || lk == CE_BOOL) && (rk == CE_INT || rk == CE_BOOL) {
            let ft = ml_ce_combine_ftag(op, lft, rft, le, re)
            let is_u = ml_ftag_is_unsigned(ft)
            let i64_min: i64 = -9223372036854775807 - 1
            if op == BOP_ADD { g_ce_kind = CE_INT; g_ce_ftag = ft; g_ce_val = ml_ce_narrow(bits.add_wrap(lv, rv), ft); return }
            if op == BOP_SUB { g_ce_kind = CE_INT; g_ce_ftag = ft; g_ce_val = ml_ce_narrow(bits.sub_wrap(lv, rv), ft); return }
            if op == BOP_MUL { g_ce_kind = CE_INT; g_ce_ftag = ft; g_ce_val = ml_ce_narrow(bits.mul_wrap(lv, rv), ft); return }
            if op == BOP_DIV {
                if rv == 0 { ml_ce_fail("division by zero in constant expression"); return }
                let q = if is_u { bits.udiv(lv, rv) } else if lv == i64_min && rv == -1 { i64_min } else { lv / rv }
                g_ce_kind = CE_INT; g_ce_ftag = ft; g_ce_val = ml_ce_narrow(q, ft); return
            }
            if op == BOP_MOD {
                if rv == 0 { ml_ce_fail("remainder by zero in constant expression"); return }
                let rem = if is_u { bits.urem(lv, rv) } else if lv == i64_min && rv == -1 { 0 } else { lv % rv }
                g_ce_kind = CE_INT; g_ce_ftag = ft; g_ce_val = ml_ce_narrow(rem, ft); return
            }
            if op == BOP_SHL { g_ce_kind = CE_INT; g_ce_ftag = ft; g_ce_val = ml_ce_narrow(lv << (rv & 63), ft); return }
            if op == BOP_SHR {
                let sh = if is_u { bits.lshr(lv, rv & 63) } else { lv >> (rv & 63) }
                g_ce_kind = CE_INT; g_ce_ftag = ft; g_ce_val = ml_ce_narrow(sh, ft); return
            }
            if op == BOP_BITOR { g_ce_kind = CE_INT; g_ce_ftag = ft; g_ce_val = ml_ce_narrow(lv | rv, ft); return }
            if op == BOP_BITAND { g_ce_kind = CE_INT; g_ce_ftag = ft; g_ce_val = ml_ce_narrow(lv & rv, ft); return }
            if op == BOP_BITXOR { g_ce_kind = CE_INT; g_ce_ftag = ft; g_ce_val = ml_ce_narrow(lv ^ rv, ft); return }
            if op >= BOP_EQ && op <= BOP_GE {
                var sat = false
                if op == BOP_EQ { sat = lv == rv }
                else if op == BOP_NE { sat = lv != rv }
                else if is_u {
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
                g_ce_kind = CE_BOOL
                g_ce_val = if sat { 1 } else { 0 }
                g_ce_ftag = FT_I64
                return
            }
        }
        ml_ce_fail("unsupported binary operation in constant expression")
        return
    }
    ml_ce_fail("unsupported expression in constant initializer")
}

fn ml_ce_eval_top(e: i64) {
    g_ce_kind = CE_ERR
    g_ce_val = 0
    g_ce_ftag = FT_I64
    g_ce_steps = 0
    g_ce_ret = 0
    g_ce_brk = 0
    g_ce_err_msg = ""
    g_ce_var_sym.clear()
    g_ce_var_kind.clear()
    g_ce_var_val.clear()
    g_ce_var_ftag.clear()
    ml_ce_eval(e, 0)
}

fn ml_eval_const_i64(e: i64) -> i64 {
    ml_ce_eval_top(e)
    if g_ce_kind == CE_ERR || g_ce_kind == CE_STR { return 0 }
    g_ce_val
}

// ===========================================================================
// 7. Expression Metadata Inference (100% Symbol-Driven & Integer-Keyed)
// ===========================================================================

fn ml_ui_sym_id(rk: i64, mth_sym: i64) -> i64 {
    let k = ml_pack2(rk, mth_sym)
    let ex = g_ml_ui_sym_cache.get_or(k, -1)
    if ex >= 0 { return ex }
    let s = native_ui_symbol(rk, sym_str(mth_sym))
    let id = if str.len(s) > 0 { sym_intern_str(s) } else { 0 }
    g_ml_ui_sym_cache.insert(k, id)
    id
}

fn ml_infer_expr_velem(e: i64) -> i64 {
    if e < 0 { return 0 }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH {
        let sym: i64 = g_n_sym0[e]
        let lidx = ml_loc_find_sym(sym)
        if lidx >= 0 { return g_ml_loc_velem[lidx] }
        let nid = mod_resolve_local_sym(g_ml_cur_mod, sym)
        if nid >= 0 && g_n_kind[nid] == NK_STATIC {
            return g_ml_static_velem.get_or(mod_mangle_sym(g_res_mod, g_res_sym), 0)
        }
        return 0
    }
    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fsym: i64 = g_n_sym0[e]
        if base >= 0 && g_n_kind[base] == NK_PATH && ml_loc_find_sym(g_n_sym0[base]) < 0 {
            let tmod = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[base])
            if tmod >= 0 {
                let nid = mod_resolve_member_sym(tmod, fsym)
                if nid >= 0 && g_n_kind[nid] == NK_STATIC {
                    return g_ml_static_velem.get_or(mod_mangle_sym(tmod, fsym), 0)
                }
            }
        }
        let bst = ml_infer_expr_stype(base)
        if bst > 0 {
            return g_ml_struct_fvelem.get_or(ml_pack2(bst, fsym), 0)
        }
        return 0
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let msym: i64 = g_n_sym0[e]
        if r >= 0 && g_n_kind[r] == NK_INDEX {
            let ve = ml_velem_from_ctor_recv(r)
            if ve != 0 && (msym == SYM_NEW || msym == SYM_WITH_CAPACITY || msym == SYM_ZEROED) {
                return ve
            }
        }
        if r >= 0 && g_n_kind[r] == NK_PATH && ml_loc_find_sym(g_n_sym0[r]) < 0 {
            let tmod = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[r])
            if tmod >= 0 {
                let nid = mod_resolve_member_sym(tmod, msym)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    return g_ml_fn_ret_velem.get_or(mod_mangle_sym(tmod, msym), 0)
                }
            }
        }
        let rst = ml_infer_expr_stype(r)
        if rst > 0 {
            let ms = g_ml_impl_mth.get_or(ml_pack2(rst, msym), 0)
            if ms > 0 { return g_ml_fn_ret_velem.get_or(ms, 0) }
        }
        return 0
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let nid = mod_resolve_local_sym(g_ml_cur_mod, g_n_sym0[cal])
            if nid >= 0 && g_n_kind[nid] == NK_FN {
                return g_ml_fn_ret_velem.get_or(mod_mangle_sym(g_res_mod, g_res_sym), 0)
            }
        }
        return 0
    }
    if k == NK_UNARY && (g_n_i0[e] == UOP_TAKE || g_n_i0[e] == UOP_MUT) {
        return ml_infer_expr_velem(g_n_i1[e])
    }
    0
}

fn ml_infer_expr_stype(e: i64) -> i64 {
    if e < 0 { return 0 }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH {
        let sym: i64 = g_n_sym0[e]
        let lidx = ml_loc_find_sym(sym)
        if lidx >= 0 { return g_ml_loc_stype[lidx] }
        let nid = mod_resolve_local_sym(g_ml_cur_mod, sym)
        if nid >= 0 && g_n_kind[nid] == NK_STATIC {
            return g_ml_static_stype.get_or(mod_mangle_sym(g_res_mod, g_res_sym), 0)
        }
        return 0
    }
    if k == NK_STRUCT_LIT { return ml_resolve_struct_lit_sym(e) }
    if k == NK_CAST { return ml_resolve_type_struct_in(g_n_i1[e], g_ml_cur_mod) }
    if k == NK_INDEX {
        let ve = ml_infer_expr_velem(g_n_i0[e])
        if ve < 0 { return 0 - ve }
        return 0
    }
    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fsym: i64 = g_n_sym0[e]
        if base >= 0 && g_n_kind[base] == NK_PATH {
            let bsym: i64 = g_n_sym0[base]
            if ml_loc_find_sym(bsym) < 0 {
                let tmod = mod_resolve_alias_sym(g_ml_cur_mod, bsym)
                if tmod >= 0 {
                    let nid = mod_resolve_member_sym(tmod, fsym)
                    if nid >= 0 && g_n_kind[nid] == NK_STATIC {
                        return g_ml_static_stype.get_or(mod_mangle_sym(tmod, fsym), 0)
                    }
                    return 0
                }
            }
        }
        let bst = ml_infer_expr_stype(base)
        if bst > 0 {
            return g_ml_struct_fstype.get_or(ml_pack2(bst, fsym), 0)
        }
        return 0
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let csym: i64 = g_n_sym0[cal]
            if ml_loc_find_sym(csym) < 0 {
                let nid = mod_resolve_local_sym(g_ml_cur_mod, csym)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    return g_ml_fn_ret_stype.get_or(mod_mangle_sym(g_res_mod, g_res_sym), 0)
                }
            }
        }
        return 0
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let msym: i64 = g_n_sym0[e]
        if r >= 0 && g_n_kind[r] == NK_PATH {
            let rsym: i64 = g_n_sym0[r]
            if ml_loc_find_sym(rsym) < 0 {
                let tmod = mod_resolve_alias_sym(g_ml_cur_mod, rsym)
                if tmod >= 0 {
                    let nid = mod_resolve_member_sym(tmod, msym)
                    if nid >= 0 && g_n_kind[nid] == NK_FN {
                        return g_ml_fn_ret_stype.get_or(mod_mangle_sym(tmod, msym), 0)
                    }
                    return 0
                }
                let nid = mod_resolve_local_sym(g_ml_cur_mod, rsym)
                if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
                    let st = mod_mangle_sym(g_res_mod, g_res_sym)
                    let ms = g_ml_impl_mth.get_or(ml_pack2(st, msym), 0)
                    if ms > 0 { return g_ml_fn_ret_stype.get_or(ms, 0) }
                    return 0
                }
            }
        }
        if r >= 0 && g_n_kind[r] == NK_FIELD_ACCESS {
            let b: i64 = g_n_i0[r]
            if b >= 0 && g_n_kind[b] == NK_PATH && ml_loc_find_sym(g_n_sym0[b]) < 0 {
                let tmod = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[b])
                if tmod >= 0 {
                    let tsym: i64 = g_n_sym0[r]
                    let tnid = mod_resolve_member_sym(tmod, tsym)
                    if tnid >= 0 && g_n_kind[tnid] == NK_STRUCT {
                        let st = mod_mangle_sym(tmod, tsym)
                        let ms = g_ml_impl_mth.get_or(ml_pack2(st, msym), 0)
                        if ms > 0 { return g_ml_fn_ret_stype.get_or(ms, 0) }
                        return 0
                    }
                }
            }
        }
        let rst = ml_infer_expr_stype(r)
        if rst > 0 {
            let ms = g_ml_impl_mth.get_or(ml_pack2(rst, msym), 0)
            if ms > 0 { return g_ml_fn_ret_stype.get_or(ms, 0) }
        }
        return 0
    }
    if k == NK_BLOCK { return ml_infer_expr_stype(g_n_i0[e]) }
    if k == NK_IF && g_n_i1[e] >= 0 { return ml_infer_expr_stype(g_n_i0[g_n_i1[e]]) }
    if k == NK_MATCH && ast_clen(e) > 0 { return ml_infer_expr_stype(g_n_i2[ast_child(e, 0)]) }
    if k == NK_TRY || k == NK_CATCH || k == NK_COMPTIME || k == NK_HANDLE || k == NK_WITH {
        return ml_infer_expr_stype(g_n_i0[e])
    }
    if k == NK_UNARY && g_n_i0[e] == UOP_TAKE { return ml_infer_expr_stype(g_n_i1[e]) }
    0
}

fn ml_infer_expr_tkinds(e: i64) -> i64 {
    if e < 0 { return 0 }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH {
        let sym: i64 = g_n_sym0[e]
        let lidx = ml_loc_find_sym(sym)
        if lidx >= 0 { return g_ml_loc_tkinds[lidx] }
        let nid = mod_resolve_local_sym(g_ml_cur_mod, sym)
        if nid >= 0 && g_n_kind[nid] == NK_FN {
            let ms = mod_mangle_sym(g_res_mod, g_res_sym)
            let np = g_ml_fn_param_count.get_or(ms, 0)
            let rlk = g_ml_fn_ret_kind.get_or(ms, LK_SCALAR)
            let rmt = g_ml_fn_ret_mtys.get_or(ms, MT_I64)
            let rsub = g_ml_fn_ret_tkinds.get_or(ms, 0)
            var pmtys = Vec[i64].with_capacity(np)
            var pi: i64 = 0
            while pi < np { pmtys.push(ml_fn_param_mty_at_sym(ms, pi)); pi += 1 }
            return ml_encode_fn_tk_str(np, rlk, rmt, rsub, pmtys)
        }
        return 0
    }
    if k == NK_CLOSURE {
        let np = ast_clen(e)
        let rty: i64 = g_n_i1[e]
        var rlk = LK_SCALAR
        var rmt = MT_I64
        var rsub: i64 = 0
        var pmtys = Vec[i64].with_capacity(np)
        var pi: i64 = 0
        while pi < np {
            let pt = g_n_i1[ast_child(e, pi)]
            var pmt = ml_type_node_to_mty(pt)
            if pmt == MT_VOID { pmt = MT_I64 }
            pmtys.push(pmt)
            pi += 1
        }
        if rty >= 0 {
            rlk = ml_infer_type_node_kind(rty)
            rmt = ml_type_node_to_mty(rty)
            rsub = ml_encode_tuple_type_kinds(rty)
        } else {
            let mark = g_ml_loc_kind.len()
            pi = 0
            while pi < np {
                let p = ast_child(e, pi)
                let pt = g_n_i1[p]
                let pk = ml_infer_type_node_kind(pt)
                ml_loc_push_all_sym(g_n_sym0[p], -1, pk, ml_lk_to_mty(pk), ml_lk_to_vsub(pk), ml_resolve_type_struct_in(pt, g_ml_cur_mod), ml_encode_tuple_type_kinds(pt), 0, 0)
                pi += 1
            }
            rlk = ml_infer_expr_kind(g_n_i0[e])
            rmt = ml_lk_to_mty(rlk)
            rsub = ml_infer_expr_tkinds(g_n_i0[e])
            ml_loc_truncate(mark)
        }
        return ml_encode_fn_tk_str(np, rlk, rmt, rsub, pmtys)
    }
    if k == NK_TUPLE {
        let n = ast_clen(e)
        if n == 0 { return 0 }
        var sb = StringBuilder.with_capacity(n * 8)
        var i: i64 = 0
        while i < n {
            if i > 0 { sb.push_byte(44) }
            let ce = ast_child(e, i)
            var ek = ml_infer_expr_kind(ce)
            if ek == LK_OWNED_STR { ek = LK_STR }
            sb.push_i64(ek)
            if ek == LK_SCALAR {
                let eft = ml_infer_expr_ftag(ce)
                if ml_ftag_is_int(eft) && eft != FT_I64 {
                    sb.push_byte(35)
                    sb.push_i64(eft)
                    g_ml_any_non_i64_field = 1
                }
            }
            let sub_tk = ml_infer_expr_tkinds(ce)
            if sub_tk > 0 {
                sb.push_byte(40)
                sb.push_str(sym_str(sub_tk))
                sb.push_byte(41)
            }
            i += 1
        }
        return sym_intern_str(sb.finish())
    }
    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fsym: i64 = g_n_sym0[e]
        let tidx = sym_parse_tuple_idx(fsym)
        if tidx >= 0 {
            let btks = ml_infer_expr_tkinds(base)
            if btks > 0 { return ml_tkinds_elem_sub(sym_str(btks), tidx) }
            return 0
        }
        if base >= 0 && g_n_kind[base] == NK_PATH && ml_loc_find_sym(g_n_sym0[base]) < 0 {
            let tmod = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[base])
            if tmod >= 0 {
                let nid = mod_resolve_member_sym(tmod, fsym)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    let ms = mod_mangle_sym(tmod, fsym)
                    let np = g_ml_fn_param_count.get_or(ms, 0)
                    let rlk = g_ml_fn_ret_kind.get_or(ms, LK_SCALAR)
                    let rmt = g_ml_fn_ret_mtys.get_or(ms, MT_I64)
                    let rsub = g_ml_fn_ret_tkinds.get_or(ms, 0)
                    var pmtys = Vec[i64].with_capacity(np)
                    var pi: i64 = 0
                    while pi < np { pmtys.push(ml_fn_param_mty_at_sym(ms, pi)); pi += 1 }
                    return ml_encode_fn_tk_str(np, rlk, rmt, rsub, pmtys)
                }
            }
        }
        return 0
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH && ml_loc_find_sym(g_n_sym0[cal]) < 0 {
            let nid = mod_resolve_local_sym(g_ml_cur_mod, g_n_sym0[cal])
            if nid >= 0 && g_n_kind[nid] == NK_FN {
                return g_ml_fn_ret_tkinds.get_or(mod_mangle_sym(g_res_mod, g_res_sym), 0)
            }
        }
        let ctks = ml_infer_expr_tkinds(cal)
        if ctks > 0 { return ml_fn_tk_ret_sub(sym_str(ctks)) }
        return 0
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let msym: i64 = g_n_sym0[e]
        if r >= 0 && g_n_kind[r] == NK_PATH && ml_loc_find_sym(g_n_sym0[r]) < 0 {
            let tmod = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[r])
            if tmod >= 0 {
                let nid = mod_resolve_member_sym(tmod, msym)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    return g_ml_fn_ret_tkinds.get_or(mod_mangle_sym(tmod, msym), 0)
                }
            }
        }
        let rst = ml_infer_expr_stype(r)
        if rst > 0 {
            let ms = g_ml_impl_mth.get_or(ml_pack2(rst, msym), 0)
            if ms > 0 { return g_ml_fn_ret_tkinds.get_or(ms, 0) }
        }
        return 0
    }
    if k == NK_BLOCK { return ml_infer_expr_tkinds(g_n_i0[e]) }
    if k == NK_IF && g_n_i1[e] >= 0 { return ml_infer_expr_tkinds(g_n_i0[g_n_i1[e]]) }
    if k == NK_MATCH && ast_clen(e) > 0 { return ml_infer_expr_tkinds(g_n_i2[ast_child(e, 0)]) }
    0
}

fn ml_array_lit_is_str(e: i64) -> bool {
    if e < 0 || g_n_kind[e] != NK_ARRAY_LIT || ast_clen(e) == 0 { return false }
    lk_is_str(ml_infer_expr_kind(ast_child(e, 0)))
}

fn ml_call_owns_result_sym(fn_sym: i64, kind: i64) -> bool {
    if kind == LK_UINODE { return g_ml_ui_owned.contains(fn_sym) }
    ml_drop_sym_id(kind) > 0
}

fn ml_fn_result_kind_and_owned(ms: i64) -> i64 {
    let rk = g_ml_fn_ret_kind.get_or(ms, LK_SCALAR)
    if g_ml_fn_ret_borrowed.contains(ms) {
        return if rk == LK_OWNED_STR { LK_STR } else { rk }
    }
    if ml_call_owns_result_sym(ms, rk) {
        g_ml_infer_owned = 1
    } else if !g_ml_fn_ret_is_ref.contains(ms) {
        let rst = g_ml_fn_ret_stype.get_or(ms, 0)
        if rst > 0 && ml_struct_drop_sym_id(rst) > 0 { g_ml_infer_owned = 1 }
    }
    rk
}

fn ml_push_pat_kinds_temp(pat: i64, lk: i64, tk: i64) {
    if pat < 0 { return }
    let pk: i64 = g_n_kind[pat]
    if pk == NK_PAT_IDENT {
        let sym: i64 = g_n_sym0[pat]
        if sym > 0 && sym != SYM_UNDERSCORE {
            let kind = if lk == LK_OWNED_STR { LK_STR } else { lk }
            ml_loc_push_all_sym(sym, -1, kind, ml_lk_to_mty(kind), ml_lk_to_vsub(kind), 0, tk, 0, 0)
        }
        return
    }
    if pk == NK_PAT_OR && ast_clen(pat) > 0 {
        ml_push_pat_kinds_temp(ast_child(pat, 0), lk, tk)
        return
    }
    if pk == NK_PAT_TUPLE {
        let tk_s = if tk > 0 { sym_str(tk) } else { "" }
        var i: i64 = 0
        while i < ast_clen(pat) {
            let ek = if tk > 0 { ml_tkinds_elem_lk(tk_s, i, LK_SCALAR) } else { LK_SCALAR }
            let sub = if tk > 0 { ml_tkinds_elem_sub(tk_s, i) } else { 0 }
            ml_push_pat_kinds_temp(ast_child(pat, i), ek, sub)
            i += 1
        }
    }
}

pub fn ml_infer_expr_kind(e: i64) -> i64 {
    g_ml_infer_owned = 0
    if e < 0 { return LK_SCALAR }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT || k == NK_LIT_CHAR || k == NK_LIT_BYTE { return LK_SCALAR }
    if k == NK_PATH {
        let sym: i64 = g_n_sym0[e]
        let lidx = ml_loc_find_sym(sym)
        if lidx >= 0 { return g_ml_loc_kind[lidx] }
        let nid = mod_resolve_local_sym(g_ml_cur_mod, sym)
        if nid >= 0 {
            let ms = mod_mangle_sym(g_res_mod, g_res_sym)
            let nk: i64 = g_n_kind[nid]
            if nk == NK_STATIC { return g_ml_static_kind.get_or(ms, LK_SCALAR) }
            if nk == NK_CONST {
                if g_ml_const_str_sym.contains(ms) || g_ml_const_str_idx.contains(ms) { return LK_STR }
                let ck = g_ml_const_kind.get_or(ms, 0)
                if ck == CE_BOOL { return LK_BOOL }
                if ck == CE_FLOAT { return LK_FLOAT }
                if ck == CE_STR { return LK_STR }
                return ml_infer_type_node_kind(g_n_i0[nid])
            }
            if nk == NK_FN { return LK_FN }
        }
        return LK_SCALAR
    }
    if k == NK_LIT_BOOL { return LK_BOOL }
    if k == NK_LIT_FLOAT { return LK_FLOAT }
    if k == NK_LIT_STR || k == NK_LIT_CSTR || k == NK_LIT_TAGSTR { return LK_STR }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        if op >= BOP_EQ && op <= BOP_OR { return LK_BOOL }
        if op == BOP_COALESCE {
            let lk = ml_infer_expr_kind(g_n_i1[e])
            g_ml_infer_owned = 0
            if lk == LK_OWNED_STR { return LK_STR }
            return lk
        }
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
    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fsym: i64 = g_n_sym0[e]
        let tidx = sym_parse_tuple_idx(fsym)
        if tidx >= 0 {
            let tks = ml_infer_expr_tkinds(base)
            if tks > 0 { return ml_tkinds_elem_lk(sym_str(tks), tidx, LK_SCALAR) }
            return LK_SCALAR
        }
        if base >= 0 && g_n_kind[base] == NK_PATH && ml_loc_find_sym(g_n_sym0[base]) < 0 {
            let tmod = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[base])
            if tmod >= 0 {
                let nid = mod_resolve_member_sym(tmod, fsym)
                if nid >= 0 {
                    let ms = mod_mangle_sym(tmod, fsym)
                    let nk: i64 = g_n_kind[nid]
                    if nk == NK_STATIC { return g_ml_static_kind.get_or(ms, LK_SCALAR) }
                    if nk == NK_CONST {
                        if g_ml_const_str_sym.contains(ms) || g_ml_const_str_idx.contains(ms) { return LK_STR }
                        let ck = g_ml_const_kind.get_or(ms, 0)
                        if ck == CE_BOOL { return LK_BOOL }
                        if ck == CE_FLOAT { return LK_FLOAT }
                        if ck == CE_STR { return LK_STR }
                        return ml_infer_type_node_kind(g_n_i0[nid])
                    }
                    if nk == NK_FN { return LK_FN }
                }
                return LK_SCALAR
            }
        }
        let st = ml_infer_expr_stype(base)
        if st > 0 {
            let fk = g_ml_struct_fkind.get_or(ml_pack2(st, fsym), -1)
            if fk >= 0 { return fk }
        }
        return LK_SCALAR
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let csym: i64 = g_n_sym0[cal]
            if ml_loc_find_sym(csym) < 0 {
                let ext = g_ml_ext_fn_ret_lk.get_or(csym, -1)
                if ext >= 0 { return ext }
                let nid = mod_resolve_local_sym(g_ml_cur_mod, csym)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    return ml_fn_result_kind_and_owned(mod_mangle_sym(g_res_mod, g_res_sym))
                }
            }
        }
        let ctks = ml_infer_expr_tkinds(cal)
        if ctks > 0 { return ml_fn_tk_ret_lk(sym_str(ctks)) }
        return LK_SCALAR
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let msym: i64 = g_n_sym0[e]
        if r >= 0 && g_n_kind[r] == NK_INDEX {
            if msym == SYM_NEW || msym == SYM_WITH_CAPACITY || msym == SYM_ZEROED {
                let ve = ml_velem_from_ctor_recv(r)
                if ve != 0 { g_ml_infer_owned = 1; return LK_FLAT_VEC }
                let b: i64 = g_n_i0[r]
                if b >= 0 && g_n_kind[b] == NK_PATH && g_n_sym0[b] == SYM_VEC {
                    g_ml_infer_owned = 1
                    return LK_VEC
                }
            }
        }
        if r >= 0 && g_n_kind[r] == NK_PATH {
            let psym: i64 = g_n_sym0[r]
            if ml_loc_find_sym(psym) < 0 {
                let pfl = sym_flags(psym)
                if (pfl & SYMF_STD_INTRINSIC) != 0 {
                    if psym == SYM_SYS || psym == SYM_ATOMIC { return LK_SCALAR }
                    let mth = sym_str(msym)
                    if psym == SYM_MEM {
                        if str.eq(mth, "load_f64") || str.eq(mth, "load_f32") || str.eq(mth, "foreign_f64") { return LK_FLOAT }
                        if str.eq(mth, "load_u8x16") { return LK_U8X16 }
                        if str.eq(mth, "load_u8x32") { return LK_U8X32 }
                        if str.eq(mth, "load_i32x4") { return LK_I32X4 }
                        if str.eq(mth, "load_i32x8") { return LK_I32X8 }
                        if str.eq(mth, "str_from_ptr") { return LK_STR }
                        return LK_SCALAR
                    }
                    if psym == SYM_CPU {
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
                    if psym == SYM_RT {
                        let rtk = rt_return_kind(mth)
                        if ml_drop_sym_id(rtk) > 0 { g_ml_infer_owned = 1 }
                        return rtk
                    }
                }
                let ssk = ml_simd_lk_from_sym(psym)
                if ssk != 0 {
                    let rtk = rt_static_ctor_kind(sym_str(psym), sym_str(msym))
                    if rtk != LK_SCALAR { g_ml_infer_owned = 0; return rtk }
                }
                if psym == SYM_VEC || psym == SYM_BYTES || psym == SYM_ARENA || psym == SYM_SB || psym == SYM_STRVEC {
                    let rtk = rt_static_ctor_kind(sym_str(psym), sym_str(msym))
                    if rtk != LK_SCALAR {
                        if ml_drop_sym_id(rtk) > 0 { g_ml_infer_owned = 1 }
                        return rtk
                    }
                }
                let tmod = mod_resolve_alias_sym(g_ml_cur_mod, psym)
                if tmod >= 0 {
                    let nid = mod_resolve_member_sym(tmod, msym)
                    if nid >= 0 && g_n_kind[nid] == NK_FN {
                        return ml_fn_result_kind_and_owned(mod_mangle_sym(tmod, msym))
                    }
                }
                let snid = mod_resolve_local_sym(g_ml_cur_mod, psym)
                if snid >= 0 && g_n_kind[snid] == NK_STRUCT {
                    let st = mod_mangle_sym(g_res_mod, g_res_sym)
                    let ms = g_ml_impl_mth.get_or(ml_pack2(st, msym), 0)
                    if ms > 0 { return ml_fn_result_kind_and_owned(ms) }
                    if ml_lk_from_sym(g_res_sym) != LK_SCALAR {
                        let rtk = rt_static_ctor_kind(sym_str(g_res_sym), sym_str(msym))
                        if rtk != LK_SCALAR {
                            if ml_drop_sym_id(rtk) > 0 { g_ml_infer_owned = 1 }
                            return rtk
                        }
                    }
                }
                if ml_lk_from_sym(psym) != LK_SCALAR {
                    let brtk = rt_static_ctor_kind(sym_str(psym), sym_str(msym))
                    if brtk != LK_SCALAR {
                        if ml_drop_sym_id(brtk) > 0 { g_ml_infer_owned = 1 }
                        return brtk
                    }
                }
            }
        }
        if r >= 0 && g_n_kind[r] == NK_FIELD_ACCESS {
            let b: i64 = g_n_i0[r]
            if b >= 0 && g_n_kind[b] == NK_PATH && ml_loc_find_sym(g_n_sym0[b]) < 0 {
                let tmod = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[b])
                if tmod >= 0 {
                    let tsym: i64 = g_n_sym0[r]
                    let tnid = mod_resolve_member_sym(tmod, tsym)
                    if tnid >= 0 && g_n_kind[tnid] == NK_STRUCT {
                        let st = mod_mangle_sym(tmod, tsym)
                        let ms = g_ml_impl_mth.get_or(ml_pack2(st, msym), 0)
                        if ms > 0 { return ml_fn_result_kind_and_owned(ms) }
                        if ml_lk_from_sym(tsym) != LK_SCALAR {
                            let rtk = rt_static_ctor_kind(sym_str(tsym), sym_str(msym))
                            if rtk != LK_SCALAR {
                                if ml_drop_sym_id(rtk) > 0 { g_ml_infer_owned = 1 }
                                return rtk
                            }
                        }
                    }
                }
            }
        }
        let rst = ml_infer_expr_stype(r)
        if rst > 0 {
            let ms = g_ml_impl_mth.get_or(ml_pack2(rst, msym), 0)
            if ms > 0 { return ml_fn_result_kind_and_owned(ms) }
        }
        let rk = ml_infer_expr_kind(r)
        if rk >= LK_UI_APP && rk <= LK_UI_ROUTE_CTX {
            let usym = ml_ui_sym_id(rk, msym)
            let decl = if usym > 0 { g_ml_ui_methods.get_or(usym, -1) } else { -1 }
            g_ml_infer_owned = 0
            if decl >= 0 { return ml_infer_type_node_kind(g_n_i1[decl]) }
        }
        if rk == LK_UINODE && msym == SYM_PROP_F64 {
            g_ml_infer_owned = 0
            return LK_FLOAT
        }
        if rk == LK_HTTP_REQ || rk == LK_HTTP_CLIENT_RESP {
            if msym == SYM_JSON { g_ml_infer_owned = 1; return LK_JSON }
            g_ml_infer_owned = 0
            if msym == SYM_QUERY_I64 || msym == SYM_STATUS { return LK_SCALAR }
            if msym == SYM_OK { return LK_BOOL }
            return LK_STR
        }
        if rk == LK_HTTP_RESP { g_ml_infer_owned = 0; return LK_HTTP_RESP }
        if rk == LK_CLI && (msym == SYM_HELP_TEXT || msym == SYM_POS || msym == SYM_SUBCOMMAND) {
            g_ml_infer_owned = 1
            return LK_OWNED_STR
        }
        if lk_is_simd(rk) {
            var a0k: i64 = LK_SCALAR
            if ast_clen(e) > 0 { a0k = ml_infer_expr_kind(g_n_i0[ast_child(e, 0)]) }
            g_ml_infer_owned = 0
            return simd_method_ret_kind(rk, sym_str(msym), a0k)
        }
        if lk_is_flat_vec(rk) {
            if msym == SYM_IS_EMPTY { g_ml_infer_owned = 0; return LK_BOOL }
            if msym == SYM_POP { g_ml_infer_owned = 0; return ml_velem_elem_lk(ml_infer_expr_velem(r)) }
            g_ml_infer_owned = 0
            return LK_SCALAR
        }
        if lk_is_bytes(rk) {
            if msym == SYM_SLICE_STR || msym == SYM_TO_STR { g_ml_infer_owned = 1; return LK_OWNED_STR }
            if msym == SYM_SLICE_COPY { g_ml_infer_owned = 1; return LK_BYTES }
            if msym == SYM_READ_F32_LE || msym == SYM_READ_F64_LE { g_ml_infer_owned = 0; return LK_FLOAT }
            if msym == SYM_SLICE_EQ || msym == SYM_SLICE_EQ_STR || msym == SYM_EQ || msym == SYM_IS_EMPTY {
                g_ml_infer_owned = 0
                return LK_BOOL
            }
        }
        if (lk_is_str(rk) && (msym == SYM_SPLIT || msym == SYM_LINES)) ||
            (rk == LK_DICT && msym == SYM_KEYS) ||
            (rk == LK_REGEX && msym == SYM_FIND_ALL)
        {
            g_ml_infer_owned = 1
            return LK_STRVEC
        }
        if (lk_is_str(rk) && (msym == SYM_PARSE_F64 || msym == SYM_PARSE_F64_OR)) ||
            (rk == LK_JSON && (msym == SYM_GET_F64 || msym == SYM_AT_F64 || str.eq(sym_str(msym), "get_path_f64"))) ||
            (rk == LK_CLI && msym == SYM_GET_F64)
        {
            g_ml_infer_owned = 0
            return LK_FLOAT
        }
        let mfl = ml_mth_fl(msym)
        if (mfl & MF_OWNED_STR_MTH) != 0 ||
            (lk_is_str(rk) && (mfl & MF_STR_OWNED_MTH) != 0) ||
            (rk == LK_REGEX && msym == SYM_REPLACE_ALL)
        {
            g_ml_infer_owned = 1
            return LK_OWNED_STR
        }
        if (rk == LK_STRVEC && (msym == SYM_GET || msym == SYM_POP)) ||
            (rk == LK_DICT && (msym == SYM_GET || msym == SYM_GET_OR)) ||
            (rk == LK_CLI && msym == SYM_GET) ||
            (rk == LK_REGEX && (msym == SYM_FIND || msym == SYM_GROUP))
        {
            g_ml_infer_owned = 1
            return LK_OWNED_STR
        }
        if rk == LK_UINODE && (msym == SYM_CHILD || msym == SYM_FIND_ID) {
            g_ml_infer_owned = 1
            return LK_UINODE
        }
        if (mfl & MF_BOOL_MTH) != 0 {
            g_ml_infer_owned = 0
            return LK_BOOL
        }
        g_ml_infer_owned = 0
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
    if k == NK_CLOSURE { return LK_FN }
    if k == NK_TUPLE { return LK_TUPLE }
    if k == NK_IS { return LK_BOOL }
    if k == NK_CAST { return ml_infer_type_node_kind(g_n_i1[e]) }
    if k == NK_INTERP_STR { g_ml_infer_owned = 1; return LK_OWNED_STR }
    if k == NK_VIEW {
        if g_n_i0[e] == VIEW_UI { g_ml_infer_owned = 1; return LK_UINODE }
        ml_lower_html_view(e)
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
    if k == NK_STRUCT_LIT {
        let sn = ml_resolve_struct_lit_sym(e)
        if ml_struct_drop_sym_id(sn) > 0 { g_ml_infer_owned = 1 }
        return LK_SCALAR
    }
    if k == NK_IF {
        let tb: i64 = g_n_i1[e]
        if tb >= 0 && g_n_i0[tb] >= 0 {
            let tk = ml_infer_expr_kind(g_n_i0[tb])
            g_ml_infer_owned = 0
            if tk == LK_OWNED_STR { return LK_STR }
            if tk != LK_SCALAR { return tk }
        }
        let eb: i64 = g_n_i2[e]
        if eb >= 0 {
            let ek = ml_infer_expr_kind(eb)
            g_ml_infer_owned = 0
            if ek == LK_OWNED_STR { return LK_STR }
            return ek
        }
        return LK_SCALAR
    }
    if k == NK_MATCH {
        let na = ast_clen(e)
        if na > 0 {
            let scr: i64 = g_n_i0[e]
            let slk = ml_infer_expr_kind(scr)
            let stk = ml_infer_expr_tkinds(scr)
            var ai: i64 = 0
            while ai < na {
                let arm = ast_child(e, ai)
                let mark = g_ml_loc_kind.len()
                ml_push_pat_kinds_temp(g_n_i0[arm], slk, stk)
                let tk = ml_infer_expr_kind(g_n_i2[arm])
                ml_loc_truncate(mark)
                g_ml_infer_owned = 0
                if tk == LK_OWNED_STR { return LK_STR }
                if tk != LK_SCALAR { return tk }
                ai += 1
            }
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
    if k == NK_TRY || k == NK_COMPTIME || k == NK_HANDLE || k == NK_WITH {
        return ml_infer_expr_kind(g_n_i0[e])
    }
    LK_SCALAR
}

// A method name alone cannot prove ownership. A user-defined slice_str may
// return a borrowed string, whereas Bytes.slice_str always allocates a copy.
fn ml_bytes_param(f: i64, receiver: i64) -> bool {
    if receiver < 0 || g_n_kind[receiver] != NK_PATH { return false }
    let rsym: i64 = g_n_sym0[receiver]
    var i = 0
    while i < ast_clen(f) {
        let p = ast_child(f, i)
        if g_n_kind[p] == NK_PARAM && g_n_sym0[p] == rsym {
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
    if k == NK_UNARY && g_n_i0[e] == UOP_TAKE { return ml_owned_result(f, kind, g_n_i1[e]) }
    if k == NK_PATH && kind == LK_STR {
        let psym: i64 = g_n_sym0[e]
        var pi: i64 = 0
        while pi < ast_clen(f) {
            let ch = ast_child(f, pi)
            if g_n_kind[ch] == NK_PARAM && g_n_i0[ch] == PM_TAKE && g_n_sym0[ch] == psym {
                return true
            }
            pi += 1
        }
        return false
    }
    if k == NK_INTERP_STR { return true }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let msym: i64 = g_n_sym0[e]
        if r >= 0 && g_n_kind[r] == NK_PATH {
            let rsym: i64 = g_n_sym0[r]
            if rsym == SYM_RT { return rt_return_kind(sym_str(msym)) == LK_OWNED_STR }
            let tmod = mod_resolve_alias_sym(g_ml_cur_mod, rsym)
            if tmod >= 0 {
                let nid = mod_resolve_member_sym(tmod, msym)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    return g_ml_fn_ret_kind.get_or(mod_mangle_sym(tmod, msym), LK_SCALAR) == LK_OWNED_STR
                }
            }
        }
        if msym == SYM_SLICE_STR { return ml_bytes_param(f, r) }
        if msym == SYM_FINISH || msym == SYM_GET_STR || msym == SYM_AT_STR ||
            msym == SYM_TO_STR || msym == SYM_TRIM || msym == SYM_JOIN
        {
            return true
        }
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let nid = mod_resolve_local_sym(g_ml_cur_mod, g_n_sym0[cal])
            if nid >= 0 && g_n_kind[nid] == NK_FN {
                return g_ml_fn_ret_kind.get_or(mod_mangle_sym(g_res_mod, g_res_sym), LK_SCALAR) == LK_OWNED_STR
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

fn ml_ret_var_mark(sym: i64) {
    if sym > 0 {
        if sym >= g_ml_ret_gen.len() { ml_ensure_sym_arrays() }
        g_ml_ret_gen[sym] = g_ml_cur_ret_gen
    }
}

fn ml_ret_var_has(sym: i64) -> bool {
    sym > 0 && sym < g_ml_ret_gen.len() && g_ml_ret_gen[sym] == g_ml_cur_ret_gen
}

fn ml_no_unbox_mark(sym: i64) {
    if sym > 0 {
        if sym >= g_ml_no_unbox_gen.len() { ml_ensure_sym_arrays() }
        g_ml_no_unbox_gen[sym] = g_ml_cur_ret_gen
    }
}

fn ml_no_unbox_has(sym: i64) -> bool {
    sym > 0 && sym < g_ml_no_unbox_gen.len() && g_ml_no_unbox_gen[sym] == g_ml_cur_ret_gen
}

fn ml_scan_pat_bound_syms(pat: i64, mut bound: HashMap) {
    if pat < 0 { return }
    let pk: i64 = g_n_kind[pat]
    if pk == NK_PAT_IDENT {
        let sym: i64 = g_n_sym0[pat]
        if sym > 0 && sym != SYM_UNDERSCORE { bound.insert(sym, 1) }
        return
    }
    if pk == NK_PAT_TUPLE || pk == NK_PAT_VARIANT || pk == NK_PAT_OR {
        var i: i64 = 0
        while i < ast_clen(pat) {
            ml_scan_pat_bound_syms(ast_child(pat, i), mut bound)
            i += 1
        }
    }
}

fn ml_mark_closure_free_escaped(id: i64, mut cbound: HashMap) {
    if id < 0 { return }
    let k: i64 = g_n_kind[id]
    if k == NK_PATH {
        let sym: i64 = g_n_sym0[id]
        if sym > 0 && !cbound.contains(sym) { ml_ret_var_mark(sym) }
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
        if pat >= 0 { ml_scan_pat_bound_syms(pat, mut cbound) }
        else {
            let bsym: i64 = g_n_sym0[id]
            if bsym > 0 { cbound.insert(bsym, 1) }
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
        let vsym: i64 = g_n_sym0[id]
        if vsym > 0 { cbound.insert(vsym, 1) }
        ml_mark_closure_free_escaped(g_n_i1[id], mut cbound)
        return
    }
    if k == NK_CLOSURE {
        var pi: i64 = 0
        while pi < ast_clen(id) { cbound.insert(g_n_sym0[ast_child(id, pi)], 1); pi += 1 }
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
            ml_scan_pat_bound_syms(g_n_i0[arm], mut cbound)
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
    if k == NK_LIT_INT || k == NK_PATH || k == NK_BINARY || k == NK_FIELD_ACCESS ||
        k == NK_INDEX || k == NK_LIT_STR || k == NK_LIT_BOOL || k == NK_LIT_FLOAT ||
        k == NK_LIT_CHAR || k == NK_LIT_BYTE || k == NK_LIT_CSTR || k == NK_LIT_BSTR ||
        k == NK_LIT_TAGSTR || k == NK_CONTINUE || k == NK_RANGE
    {
        return
    }
    if k == NK_CAST {
        let ce: i64 = g_n_i0[id]
        if ce >= 0 && g_n_kind[ce] == NK_PATH { ml_no_unbox_mark(g_n_sym0[ce]) }
        ml_scan_returned_vars(ce)
        return
    }
    if k == NK_BLOCK {
        var i: i64 = 0
        let cl = ast_clen(id)
        while i < cl { ml_scan_returned_vars(ast_child(id, i)); i += 1 }
        let t: i64 = g_n_i0[id]
        if t >= 0 {
            if g_n_kind[t] == NK_PATH { ml_ret_var_mark(g_n_sym0[t]) }
            ml_scan_returned_vars(t)
        }
        return
    }
    if k == NK_STMT_EXPR || k == NK_STMT_DEFER { ml_scan_returned_vars(g_n_i0[id]); return }
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        let init_e: i64 = g_n_i1[id]
        if init_e >= 0 {
            if g_n_kind[init_e] == NK_PATH { ml_ret_var_mark(g_n_sym0[init_e]) }
            ml_scan_returned_vars(init_e)
        }
        return
    }
    if k == NK_METHOD_CALL || k == NK_CALL {
        let recv_n: i64 = g_n_i0[id]
        if k == NK_METHOD_CALL && recv_n >= 0 && g_n_kind[recv_n] == NK_PATH && g_ml_take_self_mths.contains(g_n_sym0[id]) {
            ml_no_unbox_mark(g_n_sym0[recv_n])
        }
        ml_scan_returned_vars(recv_n)
        var mark_args_no_unbox = false
        if k == NK_METHOD_CALL {
            let msym_s: i64 = g_n_sym0[id]
            if msym_s == SYM_PUSH {
                mark_args_no_unbox = true
            } else {
                let mn = sym_str(msym_s)
                if str.eq(mn, "insert") || str.eq(mn, "set") || str.eq(mn, "put") ||
                    str.eq(mn, "push_back") || str.eq(mn, "push_front") || str.eq(mn, "store_i64") ||
                    str.eq(mn, "ptr_of")
                {
                    mark_args_no_unbox = true
                }
            }
        }
        var i: i64 = 0
        let cl = ast_clen(id)
        while i < cl {
            let arg = ast_child(id, i)
            let aval: i64 = g_n_i0[arg]
            if aval >= 0 && g_n_kind[aval] == NK_PATH {
                if g_n_i1[arg] == PM_TAKE || mark_args_no_unbox {
                    ml_no_unbox_mark(g_n_sym0[aval])
                }
            }
            ml_scan_returned_vars(aval)
            i += 1
        }
        return
    }
    if k == NK_IF {
        ml_scan_returned_vars(g_n_i0[id])
        ml_scan_returned_vars(g_n_i1[id])
        ml_scan_returned_vars(g_n_i2[id])
        return
    }
    if k == NK_ASSIGN {
        let val: i64 = g_n_i2[id]
        if val >= 0 {
            if g_n_kind[val] == NK_PATH { ml_ret_var_mark(g_n_sym0[val]) }
            ml_scan_returned_vars(val)
        }
        return
    }
    if k == NK_RETURN || k == NK_THROW || k == NK_BREAK {
        let rv: i64 = g_n_i0[id]
        if rv >= 0 {
            if g_n_kind[rv] == NK_PATH { ml_ret_var_mark(g_n_sym0[rv]) }
            ml_scan_returned_vars(rv)
        }
        return
    }
    if k == NK_WHILE || k == NK_FOR {
        ml_scan_returned_vars(g_n_i0[id])
        ml_scan_returned_vars(g_n_i1[id])
        return
    }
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
    if k == NK_CLOSURE {
        var cbound = HashMap.with_capacity(8)
        var pi: i64 = 0
        while pi < ast_clen(id) { cbound.insert(g_n_sym0[ast_child(id, pi)], 1); pi += 1 }
        ml_mark_closure_free_escaped(g_n_i0[id], mut cbound)
        ml_scan_returned_vars(g_n_i0[id])
        return
    }
    if k == NK_STMT_CHECK { ml_scan_returned_vars(g_n_i0[id]); ml_scan_returned_vars(g_n_i1[id]); return }
    if k == NK_UNARY && g_n_i0[id] == UOP_TAKE {
        let inn: i64 = g_n_i1[id]
        if inn >= 0 && g_n_kind[inn] == NK_PATH { ml_no_unbox_mark(g_n_sym0[inn]) }
        return
    }
    if k == NK_LOOP || k == NK_WITH { ml_scan_returned_vars(g_n_i0[id]); return }
    if k == NK_MATCH {
        var i: i64 = 0
        while i < ast_clen(id) { ml_scan_returned_vars(g_n_i2[ast_child(id, i)]); i += 1 }
        return
    }
    if k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE {
        var i: i64 = 0
        while i < ast_clen(id) {
            var ch = ast_child(id, i)
            if g_n_kind[ch] == NK_ARG { ch = g_n_i0[ch] }
            if ch >= 0 && g_n_kind[ch] == NK_PATH { ml_ret_var_mark(g_n_sym0[ch]) }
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

fn ml_ftag_is_unsigned(ft: i64) -> bool {
    ft == FT_U8 || ft == FT_U16 || ft == FT_U32 || ft == FT_U64
}

fn ml_ftag_is_narrow(ft: i64) -> bool {
    ft >= FT_U8 && ft <= FT_I32
}

fn ml_ftag_is_int(ft: i64) -> bool {
    ft >= FT_I64 && ft <= FT_U64
}

fn ml_const_narrow_val(v: i64, ft: i64) -> i64 {
    if ft == FT_U8 { return v & 0xFF }
    if ft == FT_U16 { return v & 0xFFFF }
    if ft == FT_U32 { return v & 0xFFFFFFFF }
    if ft == FT_I8 { return (v << 56) >> 56 }
    if ft == FT_I16 { return (v << 48) >> 48 }
    if ft == FT_I32 { return (v << 32) >> 32 }
    v
}

fn ml_infer_expr_ftag(e: i64) -> i64 {
    if e < 0 { return FT_I64 }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT {
        let sf: i64 = g_n_sym1[e]
        if sf > 0 {
            let ft = ml_ftag_from_sym(sf)
            if ml_ftag_is_int(ft) { return ft }
        }
        return FT_I64
    }
    if k == NK_PATH {
        let has_glob = g_ml_static_ftag.len() != 0 || g_ml_const_ftag.len() != 0
        if g_ml_fn_has_non_i64_loc == 0 && !has_glob { return FT_I64 }
        let sym: i64 = g_n_sym0[e]
        let li = ml_loc_find_sym(sym)
        if li >= 0 {
            let lft: i64 = g_ml_loc_ftag[li]
            if ml_ftag_is_int(lft) { return lft }
            return FT_I64
        }
        if !has_glob { return FT_I64 }
        let nid = mod_resolve_local_sym(g_ml_cur_mod, sym)
        if nid >= 0 {
            let ms = mod_mangle_sym(g_res_mod, g_res_sym)
            let nk: i64 = g_n_kind[nid]
            if nk == NK_STATIC { return g_ml_static_ftag.get_or(ms, FT_I64) }
            if nk == NK_CONST { return g_ml_const_ftag.get_or(ms, FT_I64) }
        }
        return FT_I64
    }
    if k == NK_FIELD_ACCESS {
        let has_glob = g_ml_static_ftag.len() != 0 || g_ml_const_ftag.len() != 0
        if g_ml_any_non_i64_field == 0 && !has_glob { return FT_I64 }
        let base: i64 = g_n_i0[e]
        let fsym: i64 = g_n_sym0[e]
        if has_glob && base >= 0 && g_n_kind[base] == NK_PATH && ml_loc_find_sym(g_n_sym0[base]) < 0 {
            let tmod = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[base])
            if tmod >= 0 {
                let nid = mod_resolve_member_sym(tmod, fsym)
                if nid >= 0 {
                    let ms = mod_mangle_sym(tmod, fsym)
                    let nk: i64 = g_n_kind[nid]
                    if nk == NK_STATIC { return g_ml_static_ftag.get_or(ms, FT_I64) }
                    if nk == NK_CONST { return g_ml_const_ftag.get_or(ms, FT_I64) }
                }
                return FT_I64
            }
        }
        if g_ml_any_non_i64_field != 0 {
            let tidx = sym_parse_tuple_idx(fsym)
            if tidx >= 0 {
                let btks = ml_infer_expr_tkinds(base)
                if btks > 0 { return ml_tkinds_elem_ft(sym_str(btks), tidx) }
                return FT_I64
            }
            let st = ml_infer_expr_stype(base)
            if st > 0 {
                let ft = g_ml_struct_ftag.get_or(ml_pack2(st, fsym), FT_I64)
                if ml_ftag_is_int(ft) { return ft }
            }
        }
        return FT_I64
    }
    if k == NK_INDEX {
        let base: i64 = g_n_i0[e]
        if g_ml_any_int_flat_vec == 0 && (base < 0 || g_n_kind[base] != NK_METHOD_CALL) { return FT_I64 }
        if lk_is_flat_vec(ml_infer_expr_kind(base)) {
            let ve = ml_infer_expr_velem(base)
            if ve >= FT_U8 && ve <= FT_U64 { return ve }
        }
        return FT_I64
    }
    if k == NK_CAST {
        let ft = ml_ftag_from_type_node(g_n_i1[e])
        if ml_ftag_is_int(ft) { return ft }
        return FT_I64
    }
    if k == NK_CALL {
        if g_ml_fn_ret_ftag.len() == 0 { return FT_I64 }
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH && ml_loc_find_sym(g_n_sym0[cal]) < 0 {
            let nid = mod_resolve_local_sym(g_ml_cur_mod, g_n_sym0[cal])
            if nid >= 0 && g_n_kind[nid] == NK_FN {
                return g_ml_fn_ret_ftag.get_or(mod_mangle_sym(g_res_mod, g_res_sym), FT_I64)
            }
        }
        return FT_I64
    }
    if k == NK_METHOD_CALL {
        let msym: i64 = g_n_sym0[e]
        let r: i64 = g_n_i0[e]
        if (msym == MS_PARSE_U64 || msym == MS_PARSE_U64_OR) && lk_is_str(ml_infer_expr_kind(r)) {
            return FT_U64
        }
        let has_fn = g_ml_fn_ret_ftag.len() != 0
        let maybe_pop = msym == SYM_POP && g_ml_any_int_flat_vec != 0
        if !has_fn && !maybe_pop { return FT_I64 }
        if has_fn {
            if r >= 0 && g_n_kind[r] == NK_PATH && ml_loc_find_sym(g_n_sym0[r]) < 0 {
                let tmod = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[r])
                if tmod >= 0 {
                    let nid = mod_resolve_member_sym(tmod, msym)
                    if nid >= 0 && g_n_kind[nid] == NK_FN {
                        return g_ml_fn_ret_ftag.get_or(mod_mangle_sym(tmod, msym), FT_I64)
                    }
                }
            }
            let rst = ml_infer_expr_stype(r)
            if rst > 0 {
                let ms = g_ml_impl_mth.get_or(ml_pack2(rst, msym), 0)
                if ms > 0 { return g_ml_fn_ret_ftag.get_or(ms, FT_I64) }
            }
        }
        if maybe_pop && lk_is_flat_vec(ml_infer_expr_kind(r)) {
            let ve = ml_infer_expr_velem(r)
            if ve >= FT_U8 && ve <= FT_U64 { return ve }
        }
        return FT_I64
    }
    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        if op == UOP_NEG || op == UOP_BITNOT || op == UOP_MUT || op == UOP_TAKE {
            return ml_infer_expr_ftag(g_n_i1[e])
        }
        return FT_I64
    }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        if op >= BOP_EQ && op <= BOP_OR { return FT_I64 }
        return ml_bin_result_ftag(op, g_n_i1[e], g_n_i2[e])
    }
    if k == NK_IF && g_n_i1[e] >= 0 && g_n_i2[e] >= 0 {
        let tft = ml_infer_expr_ftag(g_n_i1[e])
        if tft != FT_I64 && ml_infer_expr_ftag(g_n_i2[e]) == tft { return tft }
        return FT_I64
    }
    if k == NK_MATCH {
        let na = ast_clen(e)
        var ai: i64 = 0
        while ai < na {
            let arm = ast_child(e, ai)
            let aft = ml_infer_expr_ftag(g_n_i2[arm])
            if aft != FT_I64 { return aft }
            ai += 1
        }
        return FT_I64
    }
    if k == NK_BLOCK {
        if e == g_ml_last_block_node { return g_ml_last_block_ftag }
        return ml_infer_expr_ftag(g_n_i0[e])
    }
    if k == NK_TRY || k == NK_COMPTIME { return ml_infer_expr_ftag(g_n_i0[e]) }
    FT_I64
}

fn ml_bin_combine_ftag(op: i64, le: i64, lft: i64, re: i64, rft: i64) -> i64 {
    if op == BOP_SHL || op == BOP_SHR { return lft }
    if lft == rft { return lft }
    if lft != FT_I64 && re >= 0 && g_n_kind[re] == NK_LIT_INT && g_n_sym1[re] == 0 {
        if lft == FT_U64 || !ml_ftag_is_unsigned(lft) || g_n_i0[re] >= 0 { return lft }
    }
    if rft != FT_I64 && le >= 0 && g_n_kind[le] == NK_LIT_INT && g_n_sym1[le] == 0 {
        if rft == FT_U64 || !ml_ftag_is_unsigned(rft) || g_n_i0[le] >= 0 { return rft }
    }
    if ml_ftag_is_unsigned(lft) && ml_ftag_is_unsigned(rft) { return FT_U64 }
    FT_I64
}

fn ml_bin_result_ftag(op: i64, le: i64, re: i64) -> i64 {
    let lft = ml_infer_expr_ftag(le)
    if op == BOP_SHL || op == BOP_SHR { return lft }
    let rft = ml_infer_expr_ftag(re)
    ml_bin_combine_ftag(op, le, lft, re, rft)
}

fn ml_narrow_int(mut m: MirMod, v0: i64, ft: i64) -> i64 {
    let v = ml_ensure_ty(mut m, v0, MT_I64)
    if ft == FT_U8 {
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_AND, MT_I64, 0, r, v, ml_const_i64(mut m, 0xFF), -1, 0)
        return r
    }
    if ft == FT_U16 {
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_AND, MT_I64, 0, r, v, ml_const_i64(mut m, 0xFFFF), -1, 0)
        return r
    }
    if ft == FT_U32 {
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_AND, MT_I64, 0, r, v, ml_const_i64(mut m, 0xFFFFFFFF), -1, 0)
        return r
    }
    if ft == FT_I8 || ft == FT_I16 || ft == FT_I32 {
        let sh = if ft == FT_I8 { 56 } else if ft == FT_I16 { 48 } else { 32 }
        let s = ml_const_i64(mut m, sh)
        let t = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SHL, MT_I64, 0, t, v, s, -1, 0)
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ASHR, MT_I64, 0, r, t, s, -1, 0)
        return r
    }
    v
}

fn ml_narrow_int_checked(mut m: MirMod, v0: i64, ft: i64) -> i64 {
    let v = ml_ensure_ty(mut m, v0, MT_I64)
    let narrowed = ml_narrow_int(mut m, v, ft)
    if ml_ftag_is_narrow(ft) && g_ml_checked_arith != 0 && g_mod_is_rt[g_ml_cur_mod] == 0 {
        let trap_bb = mir_add_bb(mut m, g_ml_fid)
        let ok_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_NE, narrowed, v, trap_bb, ok_bb)
        ml_switch_bb(trap_bb)
        ml_emit_trap_ovf(mut m)
        ml_switch_bb(ok_bb)
    }
    narrowed
}

fn ml_emit_arith_op_ft(mut m: MirMod, op: i64, l0: i64, r0: i64, ft: i64) -> i64 {
    let l = ml_ensure_ty(mut m, l0, MT_I64)
    let r = ml_ensure_ty(mut m, r0, MT_I64)
    var mop = MOP_ADD
    var ovf_op = MOP_SADD_OVF
    if op == BOP_SUB { mop = MOP_SUB; ovf_op = MOP_SSUB_OVF }
    else if op == BOP_MUL { mop = MOP_MUL; ovf_op = MOP_SMUL_OVF }

    if ml_ftag_is_narrow(ft) {
        let raw = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, mop, MT_I64, 0, raw, l, r, -1, 0)
        let narrowed = ml_narrow_int(mut m, raw, ft)
        if g_ml_checked_arith != 0 && g_mod_is_rt[g_ml_cur_mod] == 0 {
            let trap_bb = mir_add_bb(mut m, g_ml_fid)
            let ok_bb = mir_add_bb(mut m, g_ml_fid)
            ml_emit_br_icmp(mut m, CC_NE, narrowed, raw, trap_bb, ok_bb)
            ml_switch_bb(trap_bb)
            ml_emit_trap_ovf(mut m)
            ml_switch_bb(ok_bb)
        }
        return narrowed
    }

    if ft == FT_U64 {
        let out = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, mop, MT_I64, 0, out, l, r, -1, 0)
        if g_ml_checked_arith != 0 && g_mod_is_rt[g_ml_cur_mod] == 0 {
            let trap_bb = mir_add_bb(mut m, g_ml_fid)
            let ok_bb = mir_add_bb(mut m, g_ml_fid)
            if op == BOP_ADD {
                ml_emit_br_icmp(mut m, CC_ULT, out, l, trap_bb, ok_bb)
            } else if op == BOP_SUB {
                ml_emit_br_icmp(mut m, CC_ULT, l, r, trap_bb, ok_bb)
            } else {
                let hi = mir_new_vreg(mut m, MT_I64)
                let _ = mir_emit(mut m, g_ml_cur_bb, MOP_MULHI_U, MT_I64, 0, hi, l, r, -1, 0)
                ml_emit_br_icmp(mut m, CC_NE, hi, ml_const_i64(mut m, 0), trap_bb, ok_bb)
            }
            ml_switch_bb(trap_bb)
            ml_emit_trap_ovf(mut m)
            ml_switch_bb(ok_bb)
        }
        return out
    }

    if g_ml_checked_arith != 0 && g_mod_is_rt[g_ml_cur_mod] == 0 {
        let ovf = mir_new_vreg(mut m, MT_BOOL)
        let _ = mir_emit(mut m, g_ml_cur_bb, ovf_op, MT_BOOL, 0, ovf, l, r, -1, 0)
        let trap_bb = mir_add_bb(mut m, g_ml_fid)
        let ok_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br(mut m, ovf, trap_bb, ok_bb)
        ml_switch_bb(trap_bb)
        ml_emit_trap_ovf(mut m)
        ml_switch_bb(ok_bb)
    }
    let out = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, mop, MT_I64, 0, out, l, r, -1, 0)
    out
}

fn ml_emit_arith_op(mut m: MirMod, op: i64, l0: i64, r0: i64) -> i64 {
    ml_emit_arith_op_ft(mut m, op, l0, r0, FT_I64)
}

fn ml_emit_div_or_mod_ft(mut m: MirMod, op: i64, l0: i64, r0: i64, span_key: i64, ft: i64) -> i64 {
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
        ml_emit_trap_div0(mut m)
        ml_switch_bb(ok_bb)
    }
    if !ml_ftag_is_unsigned(ft) {
        let rdef = m.vreg_def[r]
        let r_safe = rdef >= 0 && m.in_op[rdef] == MOP_CONST_I64 && m.in_imm[rdef] != -1
        if !r_safe {
            let type_min: i64 = if ft == FT_I8 { -128 }
                else if ft == FT_I16 { -32768 }
                else if ft == FT_I32 { -2147483648 }
                else { -9223372036854775807 - 1 }
            let checked = g_ml_checked_arith != 0 && g_mod_is_rt[g_ml_cur_mod] == 0
            let chk_min_bb = mir_add_bb(mut m, g_ml_fid)
            let ovf_bb = mir_add_bb(mut m, g_ml_fid)
            let do_div_bb = mir_add_bb(mut m, g_ml_fid)
            ml_emit_br_icmp(mut m, CC_EQ, r, ml_const_i64(mut m, -1), chk_min_bb, do_div_bb)
            ml_switch_bb(chk_min_bb)
            ml_emit_br_icmp(mut m, CC_EQ, l, ml_const_i64(mut m, type_min), ovf_bb, do_div_bb)
            if checked {
                ml_switch_bb(ovf_bb)
                ml_emit_trap_ovf(mut m)
                ml_switch_bb(do_div_bb)
                let out = mir_new_vreg(mut m, MT_I64)
                let mop = if op == BOP_MOD { MOP_SREM } else { MOP_SDIV }
                let _ = mir_emit(mut m, g_ml_cur_bb, mop, MT_I64, 0, out, l, r, -1, 0)
                if ml_ftag_is_narrow(ft) { return ml_narrow_int(mut m, out, ft) }
                return out
            } else {
                let done_bb = mir_add_bb(mut m, g_ml_fid)
                let slot = ml_alloc_typed_slot(mut m, MT_I64)
                ml_switch_bb(ovf_bb)
                let wrap_v = if op == BOP_MOD { ml_const_i64(mut m, 0) } else { ml_const_i64(mut m, type_min) }
                ml_store_slot(mut m, slot, MT_I64, 0, wrap_v)
                ml_emit_jmp(mut m, done_bb)
                ml_switch_bb(do_div_bb)
                let out = mir_new_vreg(mut m, MT_I64)
                let mop = if op == BOP_MOD { MOP_SREM } else { MOP_SDIV }
                let _ = mir_emit(mut m, g_ml_cur_bb, mop, MT_I64, 0, out, l, r, -1, 0)
                let final_out = if ml_ftag_is_narrow(ft) { ml_narrow_int(mut m, out, ft) } else { out }
                ml_store_slot(mut m, slot, MT_I64, 0, final_out)
                ml_emit_jmp(mut m, done_bb)
                ml_switch_bb(done_bb)
                return ml_load_slot(mut m, slot, MT_I64, 0)
            }
        }
    }
    let out = mir_new_vreg(mut m, MT_I64)
    var mop = if op == BOP_MOD { MOP_SREM } else { MOP_SDIV }
    if ml_ftag_is_unsigned(ft) {
        mop = if op == BOP_MOD { MOP_UREM } else { MOP_UDIV }
    }
    let _ = mir_emit(mut m, g_ml_cur_bb, mop, MT_I64, 0, out, l, r, -1, 0)
    if ml_ftag_is_narrow(ft) { return ml_narrow_int(mut m, out, ft) }
    out
}

fn ml_emit_div_or_mod(mut m: MirMod, op: i64, l0: i64, r0: i64, span_key: i64) -> i64 {
    ml_emit_div_or_mod_ft(mut m, op, l0, r0, span_key, FT_I64)
}

fn ml_emit_float_arith(mut m: MirMod, op: i64, l: i64, lk: i64, r: i64, rk: i64) -> i64 {
    let both_f32 = l >= 0 && r >= 0 && m.vreg_ty[l] == MT_F32 && m.vreg_ty[r] == MT_F32
    let ld = ml_to_f64_numeric(mut m, l, lk)
    let rd = ml_to_f64_numeric(mut m, r, rk)
    var mop = MOP_FADD
    if op == BOP_SUB { mop = MOP_FSUB }
    else if op == BOP_MUL { mop = MOP_FMUL }
    else if op == BOP_DIV { mop = MOP_FDIV }
    let out = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, g_ml_cur_bb, mop, MT_F64, 0, out, ld, rd, -1, 0)
    if both_f32 {
        let out32 = mir_new_vreg(mut m, MT_F32)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_F32, MT_F32, 0, out32, out, -1, -1, 0)
        return out32
    }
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

fn ml_emit_compound_op_ft(mut m: MirMod, aop: i64, cur: i64, rhs: i64, span_key: i64, ft: i64) -> i64 {
    if aop == AOP_ADD { return ml_emit_arith_op_ft(mut m, BOP_ADD, cur, rhs, ft) }
    if aop == AOP_SUB { return ml_emit_arith_op_ft(mut m, BOP_SUB, cur, rhs, ft) }
    if aop == AOP_MUL { return ml_emit_arith_op_ft(mut m, BOP_MUL, cur, rhs, ft) }
    if aop == AOP_DIV { return ml_emit_div_or_mod_ft(mut m, BOP_DIV, cur, rhs, span_key, ft) }
    if aop == AOP_MOD { return ml_emit_div_or_mod_ft(mut m, BOP_MOD, cur, rhs, span_key, ft) }
    let l = ml_ensure_ty(mut m, cur, MT_I64)
    let r = ml_ensure_ty(mut m, rhs, MT_I64)
    if (aop == AOP_SHL || aop == AOP_SHR) && g_ml_checked_arith != 0 && g_mod_is_rt[g_ml_cur_mod] == 0 {
        let width: i64 = if ft == FT_U8 || ft == FT_I8 { 8 }
            else if ft == FT_U16 || ft == FT_I16 { 16 }
            else if ft == FT_U32 || ft == FT_I32 { 32 }
            else { 64 }
        let trap_bb = mir_add_bb(mut m, g_ml_fid)
        let ok_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_UGE, r, ml_const_i64(mut m, width), trap_bb, ok_bb)
        ml_switch_bb(trap_bb)
        ml_emit_trap(mut m, "overflow", "shift overflow")
        ml_switch_bb(ok_bb)
    }
    var mop = MOP_AND
    if aop == AOP_BITOR { mop = MOP_OR }
    else if aop == AOP_BITXOR { mop = MOP_XOR }
    else if aop == AOP_SHL { mop = MOP_SHL }
    else if aop == AOP_SHR { mop = if ml_ftag_is_unsigned(ft) { MOP_LSHR } else { MOP_ASHR } }
    let out = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, mop, MT_I64, 0, out, l, r, -1, 0)
    if ml_ftag_is_narrow(ft) && aop != AOP_SHR { return ml_narrow_int(mut m, out, ft) }
    out
}

fn ml_emit_compound_op(mut m: MirMod, aop: i64, cur: i64, rhs: i64, span_key: i64) -> i64 {
    ml_emit_compound_op_ft(mut m, aop, cur, rhs, span_key, FT_I64)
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
        if g_n_kind[arg] == NK_PATH && ml_loc_find_sym(g_n_sym0[arg]) < 0 {
            let nid = mod_resolve_local_sym(g_ml_cur_mod, g_n_sym0[arg])
            if nid >= 0 && g_n_kind[nid] == NK_FN {
                let fid = ml_queue_fn_sym(mut m, mod_mangle_sym(g_res_mod, g_res_sym))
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
        ml_emit_trap_oob(mut m)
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
        ml_emit_trap_oob(mut m)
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
    let _ = ml_emit_rt_call2(mut m, ML_RT_BUF_GROW, MT_VOID, vp, ml_const_i64(mut m, elem_sz))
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

fn ml_emit_flat_vec_method(mut m: MirMod, rv: i64, ve: i64, msym: i64, call_e: i64) -> i64 {
    let vp = ml_ensure_ty(mut m, rv, MT_PTR)
    let esz = ml_velem_size(ve)
    let nargs = ast_clen(call_e)
    if msym == SYM_LEN {
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, r, vp, -1, -1, 8)
        return r
    }
    if msym == MS_CAP {
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, r, vp, -1, -1, 16)
        return r
    }
    if msym == SYM_IS_EMPTY {
        let lv = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
        let r = mir_new_vreg(mut m, MT_BOOL)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, lv, ml_const_i64(mut m, 0), -1, 0)
        return r
    }
    if msym == SYM_CLEAR {
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, vp, ml_const_i64(mut m, 0), -1, 8)
        return ml_const_i64(mut m, 0)
    }
    if msym == SYM_SET_LEN && nargs >= 1 {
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
    if msym == MS_RESERVE && nargs >= 1 {
        let ex = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let _ = ml_emit_rt_call3(mut m, ML_RT_BUF_RESERVE, MT_VOID, vp, ex, ml_const_i64(mut m, esz))
        return ml_const_i64(mut m, 0)
    }
    if msym == MS_RESIZE_ZEROED && nargs >= 1 {
        let nl = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(call_e, 0)]), MT_I64)
        if g_ml_terminated != 0 { return ml_const_i64(mut m, 0) }
        let _ = ml_emit_rt_call3(mut m, ML_RT_BUF_RESIZE_ZEROED, MT_VOID, vp, nl, ml_const_i64(mut m, esz))
        return ml_const_i64(mut m, 0)
    }
    if msym == MS_PUSH_ZEROED {
        let idx_slot = ml_alloc_slot(mut m, 8, 8)
        let ep = ml_emit_flat_vec_alloc_slot(mut m, vp, esz, idx_slot)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_MEMSET, MT_VOID, 0, -1, ep, ml_const_i64(mut m, 0), ml_const_i64(mut m, esz), 0)
        return ml_load_slot(mut m, idx_slot, MT_I64, 0)
    }
    if msym == SYM_PUSH && nargs >= 1 {
        let a0: i64 = g_n_i0[ast_child(call_e, 0)]
        if ml_velem_is_struct(ve) {
            if a0 >= 0 && g_n_kind[a0] == NK_STRUCT_LIT {
                let ssym = ml_resolve_struct_lit_sym(a0)
                let nf = ast_clen(a0)
                var vals = Vec[i64].with_capacity(nf)
                var offs = Vec[i64].with_capacity(nf)
                var tags = Vec[i64].with_capacity(nf)
                var fi: i64 = 0
                while fi < nf {
                    let f = ast_child(a0, fi)
                    let key = ml_pack2(ssym, g_n_sym0[f])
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
    if msym == SYM_POP {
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
        let res = mir_new_vreg(mut m, emty)
        ml_emit_phi2(mut m, g_ml_cur_bb, emty, res, emp_bb, zv, ok_bb, pv)
        return res
    }
    ml_error(mut m, call_e, str.concat("unsupported vector ", sym_str(msym)))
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

fn ml_try_stack_unbox(mut m: MirMod, var_sym: i64, init_e: i64, decl_velem: i64) -> i64 {
    g_ml_su_velem = 0
    if ml_ret_var_has(var_sym) || ml_no_unbox_has(var_sym) || init_e < 0 || g_n_kind[init_e] != NK_METHOD_CALL { return -1 }
    let r: i64 = g_n_i0[init_e]
    let msym: i64 = g_n_sym0[init_e]
    if msym != SYM_NEW && msym != SYM_WITH_CAPACITY && msym != SYM_ZEROED { return -1 }

    var ve = ml_velem_from_ctor_recv(r)
    var is_vec_ctor = ve != 0
    if !is_vec_ctor && r >= 0 && g_n_kind[r] == NK_INDEX {
        let b: i64 = g_n_i0[r]
        if b >= 0 && g_n_kind[b] == NK_PATH && g_n_sym0[b] == SYM_VEC { is_vec_ctor = true }
    }
    if !is_vec_ctor && r >= 0 && g_n_kind[r] == NK_PATH && g_n_sym0[r] == SYM_VEC {
        is_vec_ctor = true
        if decl_velem != 0 { ve = decl_velem }
    }
    if is_vec_ctor {
        let hdr = ml_alloc_slot(mut m, 24, 8)
        if ve != 0 {
            let esz = ml_velem_size(ve)
            if msym == SYM_NEW {
                let _ = ml_emit_rt_call1(mut m, ML_RT_BYTES_INIT, MT_VOID, hdr)
            } else {
                let nval = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(init_e, 0)]), MT_I64)
                let sym = if msym == SYM_WITH_CAPACITY { ML_RT_BUF_INIT_CAP } else { ML_RT_BUF_INIT_ZEROED }
                let _ = ml_emit_rt_call3(mut m, sym, MT_VOID, hdr, nval, ml_const_i64(mut m, esz))
            }
            let slot = ml_alloc_slot(mut m, 8, 8)
            ml_store_slot(mut m, slot, MT_PTR, 0, hdr)
            g_ml_su_kind = LK_STACK_FLAT_VEC
            g_ml_su_velem = ve
            return slot
        }
        if msym == SYM_NEW {
            let _ = ml_emit_rt_call1(mut m, ML_RT_VEC_INIT, MT_VOID, hdr)
        } else {
            let nval = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(init_e, 0)]), MT_I64)
            let sym = if msym == SYM_WITH_CAPACITY { ML_RT_VEC_INIT_CAP } else { ML_RT_VEC_INIT_ZEROED }
            let _ = ml_emit_rt_call2(mut m, sym, MT_VOID, hdr, nval)
        }
        let slot = ml_alloc_slot(mut m, 8, 8)
        ml_store_slot(mut m, slot, MT_PTR, 0, hdr)
        g_ml_su_kind = LK_STACK_VEC
        return slot
    }
    if r >= 0 && g_n_kind[r] == NK_PATH && g_n_sym0[r] == SYM_BYTES {
        let hdr = ml_alloc_slot(mut m, 24, 8)
        if msym == SYM_NEW {
            let _ = ml_emit_rt_call1(mut m, ML_RT_BYTES_INIT, MT_VOID, hdr)
        } else {
            let nval = ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(init_e, 0)]), MT_I64)
            let sym = if msym == SYM_WITH_CAPACITY { ML_RT_BYTES_INIT_CAP } else { ML_RT_BYTES_INIT_ZEROED }
            let _ = ml_emit_rt_call2(mut m, sym, MT_VOID, hdr, nval)
        }
        let slot = ml_alloc_slot(mut m, 8, 8)
        ml_store_slot(mut m, slot, MT_PTR, 0, hdr)
        g_ml_su_kind = LK_STACK_BYTES
        return slot
    }
    -1
}

fn ml_inst_rt_sym(rk: i64, pfx: str, msym: i64) -> i64 {
    let k = ml_pack2(rk, msym)
    let ex = g_ml_inst_rt_cache.get_or(k, 0)
    if ex > 0 { return ex }
    let sid = sym_intern_str(str.concat(pfx, sym_str(msym)))
    g_ml_inst_rt_cache.insert(k, sid)
    sid
}

fn ml_emit_static_stdlib_sym(mut m: MirMod, typ_sym: i64, msym: i64, av: Vec[i64]) -> i64 {
    if typ_sym == SYM_RT { return ml_emit_rt_intrinsic(mut m, sym_str(msym), av) }
    let ck = ml_pack2(typ_sym, msym)
    let cached = g_ml_static_rt_cache.get_or(ck, 0)
    if cached > 0 {
        return ml_emit_rt_call_sym(mut m, cached, MT_PTR, av)
    }
    let typ = sym_str(typ_sym)
    let method = sym_str(msym)
    var rsym: i64 = 0
    if typ_sym == SYM_VEC {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_vec_new") }
        else if msym == SYM_WITH_CAPACITY { rsym = ML_RT_VEC_WITH_CAP }
        else if msym == SYM_ZEROED { rsym = sym_intern_str("grace_vec_zeroed") }
    } else if typ_sym == SYM_BYTES {
        if msym == SYM_NEW { rsym = ML_RT_BYTES_NEW }
        else if msym == SYM_WITH_CAPACITY { rsym = sym_intern_str("grace_bytes_with_capacity") }
        else if msym == SYM_ZEROED { rsym = sym_intern_str("grace_bytes_zeroed") }
        else if msym == MS_FROM_STR { rsym = sym_intern_str("grace_bytes_from_str") }
    } else if typ_sym == SYM_ARENA {
        if msym == SYM_NEW || msym == SYM_WITH_CAPACITY { return ml_emit_rt_call0(mut m, sym_intern_str("grace_arena_new"), MT_PTR) }
    } else if str.eq(typ, "HashMap") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_map_new") }
        else if msym == SYM_WITH_CAPACITY { rsym = sym_intern_str("grace_map_with_capacity") }
    } else if str.eq(typ, "SecureMap") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_smap_new") }
        else if msym == SYM_WITH_CAPACITY { rsym = sym_intern_str("grace_smap_with_capacity") }
    } else if str.eq(typ, "HashSet") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_set_new") }
        else if msym == SYM_WITH_CAPACITY { rsym = sym_intern_str("grace_set_with_capacity") }
    } else if str.eq(typ, "StrMap") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_strmap_new") }
        else if msym == SYM_WITH_CAPACITY { rsym = sym_intern_str("grace_strmap_with_capacity") }
    } else if str.eq(typ, "BitSet") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_bitset_new") }
    } else if str.eq(typ, "Deque") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_deque_new") }
        else if msym == SYM_WITH_CAPACITY { rsym = sym_intern_str("grace_deque_with_capacity") }
    } else if str.eq(typ, "BinaryHeap") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_heap_new") }
        else if msym == SYM_WITH_CAPACITY { rsym = sym_intern_str("grace_heap_with_capacity") }
    } else if typ_sym == SYM_SB {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_sb_new") }
        else if msym == SYM_WITH_CAPACITY { rsym = ML_RT_SB_WITH_CAP }
    } else if typ_sym == SYM_STRVEC {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_strvec_new") }
        else if msym == SYM_WITH_CAPACITY { rsym = ML_RT_STRVEC_WITH_CAP }
    } else if str.eq(typ, "Html") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_html_new") }
        else if msym == SYM_WITH_CAPACITY { rsym = ML_RT_HTML_WITH_CAP }
    } else if typ_sym == MS_HTTP_SERVER {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_http_new") }
    } else if typ_sym == SYM_JSONDOC {
        if msym == SYM_PARSE { rsym = sym_intern_str("grace_json_parse") }
    } else if str.eq(typ, "JsonBuilder") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_jb_new") }
        else if msym == SYM_WITH_CAPACITY { rsym = sym_intern_str("grace_jb_with_capacity") }
    } else if str.eq(typ, "Dict") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_dict_new") }
        else if msym == SYM_WITH_CAPACITY { rsym = sym_intern_str("grace_dict_with_capacity") }
    } else if str.eq(typ, "Regex") {
        if str.eq(method, "compile") { rsym = sym_intern_str("grace_regex_compile") }
    } else if str.eq(typ, "Cli") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_cli_new") }
    } else if typ_sym == SYM_RESPONSE {
        let sym = sym_intern_str(str.concat("grace_http_resp_", method))
        if av.len() == 1 && (str.eq(method, "html") || str.eq(method, "text") || str.eq(method, "json")) {
            return ml_emit_rt_call2(mut m, sym, MT_PTR, ml_const_i64(mut m, 200), av[0])
        } else if av.len() == 1 && str.eq(method, "redirect") {
            return ml_emit_rt_call2(mut m, sym, MT_PTR, av[0], ml_const_i64(mut m, 302))
        } else if av.len() == 0 && str.eq(method, "empty") {
            return ml_emit_rt_call1(mut m, sym, MT_PTR, ml_const_i64(mut m, 204))
        } else { return ml_emit_rt_call_sym(mut m, sym, MT_PTR, av) }
    } else if str.eq(typ, "Rng") {
        if str.eq(method, "seeded") { rsym = sym_intern_str("grace_rng_seeded") }
    } else if str.eq(typ, "AtomicI64") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_atomic_new") }
    } else if str.eq(typ, "Mutex") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_mutex_new") }
    } else if str.eq(typ, "EventLoop") {
        if msym == SYM_NEW { rsym = sym_intern_str("grace_evloop_new") }
        else if str.eq(method, "with_backend") { rsym = sym_intern_str("grace_evloop_with_backend") }
    } else if str.eq(typ, "Clock") {
        if str.eq(method, "now") { return ml_emit_rt_call0(mut m, sym_intern_str("grace_clock_now_ns"), MT_I64) }
    } else if typ_sym == SYM_TASK {
        if str.eq(method, "sleep") { let _ = ml_emit_rt_call_sym(mut m, sym_intern_str("grace_task_sleep_ns"), MT_VOID, av); return ml_const_i64(mut m, 0) }
    }
    if rsym > 0 {
        g_ml_static_rt_cache.insert(ck, rsym)
        return ml_emit_rt_call_sym(mut m, rsym, MT_PTR, av)
    }
    -1
}

fn ml_prep_inst_args(vp: i64, av: Vec[i64]) {
    g_ml_tmp_args.clear()
    g_ml_tmp_args.push(vp)
    var i: i64 = 0
    let n = av.len()
    while i < n { g_ml_tmp_args.push(av[i]); i += 1 }
}

fn ml_emit_instance_stdlib_sym(mut m: MirMod, rk: i64, rv: i64, msym: i64, av: Vec[i64]) -> i64 {
    let vp = ml_ensure_ty(mut m, rv, MT_PTR)

    // Inline fast paths for Vec (zero scratch alloc!)
    if lk_is_vec(rk) {
        if msym == SYM_PUSH && av.len() >= 1 {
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
            let _ = ml_emit_rt_call2(mut m, ML_RT_VEC_GROW, MT_VOID, vp, val)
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
        if msym == SYM_LEN {
            let r = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, r, vp, -1, -1, 8)
            return r
        }
        if msym == MS_CAP {
            let r = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, r, vp, -1, -1, 16)
            return r
        }
        if msym == SYM_IS_EMPTY {
            let lv = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, lv, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        if msym == MS_RESERVE && av.len() >= 1 {
            let _ = ml_emit_rt_call3(mut m, ML_RT_BUF_RESERVE, MT_VOID, vp, ml_ensure_ty(mut m, av[0], MT_I64), ml_const_i64(mut m, 8))
            return ml_const_i64(mut m, 0)
        }
        if msym == SYM_POP {
            ml_prep_inst_args(vp, av)
            return ml_emit_rt_call_sym(mut m, ML_RT_VEC_POP, MT_I64, g_ml_tmp_args)
        }
        if msym == SYM_CLEAR {
            ml_prep_inst_args(vp, av)
            let _ = ml_emit_rt_call_sym(mut m, ML_RT_VEC_CLEAR, MT_VOID, g_ml_tmp_args)
            return ml_const_i64(mut m, 0)
        }
        return -1
    } else if lk_is_bytes(rk) {
        if (msym == SYM_PUSH || msym == MS_PUSH_BYTE) && av.len() >= 1 {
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
            let _ = ml_emit_rt_call2(mut m, ML_RT_BYTES_GROW, MT_VOID, vp, val)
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
        if msym == SYM_LEN {
            let r = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, r, vp, -1, -1, 8)
            return r
        }
        if msym == MS_CAP {
            let r = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, r, vp, -1, -1, 16)
            return r
        }
        if msym == SYM_IS_EMPTY {
            let lv = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, lv, vp, -1, -1, 8)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, lv, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        ml_prep_inst_args(vp, av)
        let rsym = ml_inst_rt_sym(LK_BYTES, "grace_bytes_", msym)
        if msym == SYM_SLICE_STR || msym == SYM_TO_STR || msym == SYM_SLICE_COPY {
            return ml_emit_rt_call_sym(mut m, rsym, MT_PTR, g_ml_tmp_args)
        }
        if (ml_mth_fl(msym) & MF_BYTES_I64_MTH) != 0 {
            return ml_emit_rt_call_sym(mut m, rsym, MT_I64, g_ml_tmp_args)
        }
        let _ = ml_emit_rt_call_sym(mut m, rsym, MT_VOID, g_ml_tmp_args)
        return ml_const_i64(mut m, 0)
    }

    ml_prep_inst_args(vp, av)

    if rk == LK_HASHMAP {
        if msym == MS_INSERT || msym == SYM_CLEAR {
            let _ = ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_map_", msym), MT_VOID, g_ml_tmp_args)
            return ml_const_i64(mut m, 0)
        }
        if msym == SYM_IS_EMPTY {
            let l = ml_emit_rt_call_sym(mut m, ML_RT_MAP_LEN, MT_I64, g_ml_tmp_args)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, l, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        return ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_map_", msym), MT_I64, g_ml_tmp_args)
    } else if rk == LK_HASHSET {
        if msym == SYM_CLEAR {
            let _ = ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_set_", msym), MT_VOID, g_ml_tmp_args)
            return ml_const_i64(mut m, 0)
        }
        return ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_set_", msym), MT_I64, g_ml_tmp_args)
    } else if rk == LK_STRMAP {
        if msym == MS_INSERT || msym == SYM_CLEAR {
            let _ = ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_strmap_", msym), MT_VOID, g_ml_tmp_args)
            return ml_const_i64(mut m, 0)
        }
        return ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_strmap_", msym), MT_I64, g_ml_tmp_args)
    } else if rk == LK_BITSET {
        let method = sym_str(msym)
        let rsym = ml_inst_rt_sym(rk, "grace_bitset_", msym)
        if str.eq(method, "test") || str.eq(method, "count") || str.eq(method, "next_set") {
            return ml_emit_rt_call_sym(mut m, rsym, MT_I64, g_ml_tmp_args)
        }
        let _ = ml_emit_rt_call_sym(mut m, rsym, MT_VOID, g_ml_tmp_args)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_DEQUE {
        let method = sym_str(msym)
        let rsym = ml_inst_rt_sym(rk, "grace_deque_", msym)
        if str.eq(method, "push_back") || str.eq(method, "push_front") || msym == SYM_CLEAR {
            let _ = ml_emit_rt_call_sym(mut m, rsym, MT_VOID, g_ml_tmp_args)
            return ml_const_i64(mut m, 0)
        }
        return ml_emit_rt_call_sym(mut m, rsym, MT_I64, g_ml_tmp_args)
    } else if rk == LK_HEAP {
        let rsym = ml_inst_rt_sym(rk, "grace_heap_", msym)
        if msym == SYM_PUSH || msym == SYM_CLEAR {
            let _ = ml_emit_rt_call_sym(mut m, rsym, MT_VOID, g_ml_tmp_args)
            return ml_const_i64(mut m, 0)
        }
        return ml_emit_rt_call_sym(mut m, rsym, MT_I64, g_ml_tmp_args)
    } else if rk == LK_SB {
        if msym == SYM_FINISH { return ml_emit_rt_call_sym(mut m, ML_RT_SB_FINISH, MT_PTR, g_ml_tmp_args) }
        if msym == SYM_LEN { return ml_emit_rt_call_sym(mut m, ML_RT_SB_LEN, MT_I64, g_ml_tmp_args) }
        let rsym = ml_inst_rt_sym(rk, "grace_sb_", msym)
        if rsym == ML_RT_SB_CAP { return ml_emit_rt_call_sym(mut m, ML_RT_SB_CAP, MT_I64, g_ml_tmp_args) }
        if rsym == ML_RT_SB_PUSH_F64 && g_ml_tmp_args.len() >= 2 {
            g_ml_tmp_args[1] = ml_ensure_ty(mut m, ml_to_f64_numeric(mut m, g_ml_tmp_args[1], LK_FLOAT), MT_I64)
        }
        let _ = ml_emit_rt_call_sym(mut m, rsym, MT_VOID, g_ml_tmp_args)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_STRVEC {
        if msym == SYM_GET { return ml_emit_rt_call_sym(mut m, ML_RT_STRVEC_GET, MT_PTR, g_ml_tmp_args) }
        if msym == SYM_PUSH {
            let _ = ml_emit_rt_call_sym(mut m, ML_RT_STRVEC_PUSH, MT_VOID, g_ml_tmp_args)
            return ml_const_i64(mut m, 0)
        }
        if msym == SYM_LEN { return ml_emit_rt_call_sym(mut m, ML_RT_STRVEC_LEN, MT_I64, g_ml_tmp_args) }
        if msym == SYM_POP || msym == SYM_JOIN {
            return ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_strvec_", msym), MT_PTR, g_ml_tmp_args)
        }
        if msym == SYM_IS_EMPTY {
            let l = ml_emit_rt_call_sym(mut m, ML_RT_STRVEC_LEN, MT_I64, g_ml_tmp_args)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, l, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        let _ = ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_strvec_", msym), MT_VOID, g_ml_tmp_args)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_DICT {
        let rsym = ml_inst_rt_sym(rk, "grace_dict_", msym)
        if msym == SYM_GET || msym == SYM_GET_OR || msym == SYM_KEYS {
            return ml_emit_rt_call_sym(mut m, rsym, MT_PTR, g_ml_tmp_args)
        }
        if msym == SYM_SET || msym == SYM_CLEAR {
            let _ = ml_emit_rt_call_sym(mut m, rsym, MT_VOID, g_ml_tmp_args)
            return ml_const_i64(mut m, 0)
        }
        return ml_emit_rt_call_sym(mut m, rsym, MT_I64, g_ml_tmp_args)
    } else if rk == LK_CLI {
        let is_str = msym == SYM_GET || msym == SYM_POS || msym == SYM_SUBCOMMAND || msym == SYM_HELP_TEXT
        let rty = if is_str { MT_PTR } else if msym == SYM_GET_F64 { MT_F64 } else { MT_I64 }
        return ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_cli_", msym), rty, g_ml_tmp_args)
    } else if rk == LK_HTTP {
        let method = sym_str(msym)
        if av.len() == 2 && (str.eq(method, "get") || str.eq(method, "post") || str.eq(method, "put") ||
            str.eq(method, "patch") || str.eq(method, "delete") || str.eq(method, "any")) {
            let mstr = ml_const_str(mut m, if str.eq(method, "any") { "*" } else { method.to_upper() })
            return ml_emit_rt_call4(mut m, sym_intern_str("grace_http_route"), MT_I64, vp, mstr, av[0], av[1])
        }
        return ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_http_", msym), MT_I64, g_ml_tmp_args)
    } else if rk == LK_HTTP_REQ {
        let ty = if msym == SYM_QUERY_I64 { MT_I64 } else { MT_PTR }
        return ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_http_req_", msym), ty, g_ml_tmp_args)
    } else if rk == LK_HTTP_RESP {
        let rsym = if msym == SYM_STATUS { sym_intern_str("grace_http_resp_set_status") } else { ml_inst_rt_sym(rk, "grace_http_resp_", msym) }
        return ml_emit_rt_call_sym(mut m, rsym, MT_PTR, g_ml_tmp_args)
    } else if rk == LK_HTTP_CLIENT_RESP {
        let ty = if msym == SYM_STATUS || msym == SYM_OK { MT_I64 } else { MT_PTR }
        return ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_http_cresp_", msym), ty, g_ml_tmp_args)
    } else if rk == LK_HTML {
        if msym == SYM_FINISH { return ml_emit_rt_call_sym(mut m, ML_RT_HTML_FINISH, MT_PTR, g_ml_tmp_args) }
        if msym == SYM_LEN { return ml_emit_rt_call_sym(mut m, sym_intern_str("grace_html_len"), MT_I64, g_ml_tmp_args) }
        let _ = ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_html_", msym), MT_VOID, g_ml_tmp_args)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_UINODE {
        if msym == SYM_PROP_F64 && av.len() == 2 {
            g_ml_tmp_args[2] = ml_to_f64_numeric(mut m, av[1], LK_SCALAR)
            return ml_emit_rt_call_sym(mut m, ML_RT_UI_PROP_F64, MT_F64, g_ml_tmp_args)
        }
        let method = sym_str(msym)
        let rsym = ml_inst_rt_sym(rk, "grace_ui_", msym)
        if msym == SYM_HAS_PROP || str.eq(method, "child_count") || str.eq(method, "diff_count") {
            return ml_emit_rt_call_sym(mut m, rsym, MT_I64, g_ml_tmp_args)
        }
        return ml_emit_rt_call_sym(mut m, rsym, MT_PTR, g_ml_tmp_args)
    } else if rk == LK_JSON {
        let rsym = ml_inst_rt_sym(rk, "grace_json_", msym)
        if msym == SYM_GET_STR || msym == SYM_GET_PATH || msym == SYM_AT_STR {
            return ml_emit_rt_call_sym(mut m, rsym, MT_PTR, g_ml_tmp_args)
        }
        if msym == SYM_GET_F64 || msym == SYM_AT_F64 || str.eq(sym_str(msym), "get_path_f64") {
            return ml_emit_rt_call_sym(mut m, rsym, MT_F64, g_ml_tmp_args)
        }
        return ml_emit_rt_call_sym(mut m, rsym, MT_I64, g_ml_tmp_args)
    } else if rk == LK_JSON_BUILDER {
        if msym == SYM_FINISH { return ml_emit_rt_call_sym(mut m, sym_intern_str("grace_jb_finish"), MT_PTR, g_ml_tmp_args) }
        let _ = ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_jb_", msym), MT_VOID, g_ml_tmp_args)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_REGEX {
        let rsym = ml_inst_rt_sym(rk, "grace_regex_", msym)
        if msym == SYM_FIND || msym == SYM_GROUP || msym == SYM_FIND_ALL || msym == SYM_REPLACE_ALL {
            return ml_emit_rt_call_sym(mut m, rsym, MT_PTR, g_ml_tmp_args)
        }
        return ml_emit_rt_call_sym(mut m, rsym, MT_I64, g_ml_tmp_args)
    } else if rk == LK_ATOMIC {
        if msym == SYM_STORE {
            let _ = ml_emit_rt_call_sym(mut m, sym_intern_str("grace_atomic_store"), MT_VOID, g_ml_tmp_args)
            return ml_const_i64(mut m, 0)
        }
        return ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_atomic_", msym), MT_I64, g_ml_tmp_args)
    } else if rk == LK_MUTEX {
        if str.eq(sym_str(msym), "try_lock") { return ml_emit_rt_call_sym(mut m, sym_intern_str("grace_mutex_try_lock"), MT_BOOL, g_ml_tmp_args) }
        let _ = ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_mutex_", msym), MT_VOID, g_ml_tmp_args)
        return ml_const_i64(mut m, 0)
    } else if rk == LK_RNG {
        if str.eq(sym_str(msym), "fill_bytes") {
            let _ = ml_emit_rt_call_sym(mut m, sym_intern_str("grace_rng_fill_bytes"), MT_VOID, g_ml_tmp_args)
            return ml_const_i64(mut m, 0)
        }
        return ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(rk, "grace_rng_", msym), MT_I64, g_ml_tmp_args)
    } else if rk == LK_ARENA {
        if str.eq(sym_str(msym), "alloc") { return ml_emit_rt_call_sym(mut m, sym_intern_str("grace_arena_alloc"), MT_PTR, g_ml_tmp_args) }
    } else if rk == LK_EVENT_LOOP {
        let method = sym_str(msym)
        if str.eq(method, "backend") { return ml_emit_rt_call_sym(mut m, sym_intern_str("grace_evloop_backend"), MT_PTR, g_ml_tmp_args) }
        if str.eq(method, "wake") {
            let _ = ml_emit_rt_call_sym(mut m, sym_intern_str("grace_evloop_wake"), MT_VOID, g_ml_tmp_args)
            return ml_const_i64(mut m, 0)
        }
        let rsym = if str.eq(method, "mod_fd") { sym_intern_str("grace_evloop_mod") } else { ml_inst_rt_sym(rk, "grace_evloop_", msym) }
        return ml_emit_rt_call_sym(mut m, rsym, MT_I64, g_ml_tmp_args)
    } else if lk_is_str(rk) {
        if msym == MS_PARSE_I64 || msym == MS_PARSE_I64_OR {
            if av.len() == 0 { g_ml_tmp_args.push(ml_const_i64(mut m, 0)) }
            return ml_emit_rt_call_sym(mut m, ML_RT_STR_PARSE_I64_OR, MT_I64, g_ml_tmp_args)
        }
        if msym == MS_PARSE_U64 || msym == MS_PARSE_U64_OR {
            if av.len() == 0 { g_ml_tmp_args.push(ml_const_i64(mut m, 0)) }
            return ml_emit_rt_call_sym(mut m, ML_RT_STR_PARSE_U64_OR, MT_I64, g_ml_tmp_args)
        }
        if msym == SYM_PARSE_F64 || msym == SYM_PARSE_F64_OR {
            if av.len() == 0 { g_ml_tmp_args.push(ml_const_i64(mut m, 0)) }
            return ml_emit_rt_call_sym(mut m, ML_RT_STR_PARSE_F64_OR, MT_F64, g_ml_tmp_args)
        }
        if msym == SYM_LEN { return ml_emit_rt_call_sym(mut m, ML_RT_STR_LEN, MT_I64, g_ml_tmp_args) }
        if msym == SYM_IS_EMPTY {
            let l = ml_emit_rt_call_sym(mut m, ML_RT_STR_LEN, MT_I64, g_ml_tmp_args)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, l, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        if msym == SYM_BYTE_AT { return ml_emit_rt_call_sym(mut m, ML_RT_STR_BYTE_AT, MT_I64, g_ml_tmp_args) }
        if (ml_mth_fl(msym) & MF_STR_CMP_MTH) != 0 {
            return ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(LK_STR, "grace_str_", msym), MT_I64, g_ml_tmp_args)
        }
        if msym == SYM_CONTAINS {
            let idx = ml_emit_rt_call_sym(mut m, ML_RT_STR_FIND, MT_I64, g_ml_tmp_args)
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_SGE, r, idx, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        if msym == SYM_SPLIT || msym == SYM_LINES {
            return ml_emit_rt_call_sym(mut m, ml_inst_rt_sym(LK_STR, "grace_str_", msym), MT_PTR, g_ml_tmp_args)
        }
        if (ml_mth_fl(msym) & MF_STR_OWNED_MTH) != 0 {
            let text_method = str_owned_method(sym_str(msym))
            if text_method != "" { return ml_emit_rt_call_sym(mut m, sym_intern_str(str.concat("grace_str_", text_method)), MT_PTR, g_ml_tmp_args) }
        }
    }
    -1
}

// ===========================================================================
// 12. Enums, Direct/Indirect Calls, Closures, Thunks & References
// ===========================================================================

fn ml_emit_enum_construct_sym(mut m: MirMod, en_sym: i64, vidx: i64, args_node: i64) -> i64 {
    var nargs: i64 = 0
    if args_node >= 0 { nargs = ast_clen(args_node) }
    let is_niche = g_ml_enum_niche.get_or(en_sym, 0) == 1
    if is_niche {
        if vidx == 0 { return ml_const_i64(mut m, 0) }
        let mark = g_ml_arg_stk.len()
        var i: i64 = 0
        while i < nargs {
            g_ml_arg_stk.push(ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(args_node, i)]), MT_I64))
            if g_ml_terminated != 0 { g_ml_arg_stk.set_len(mark); return ml_const_i64(mut m, 0) }
            i += 1
        }
        let mem = ml_emit_alloc_struct(mut m, nargs * 8)
        i = 0
        while i < nargs {
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, mem, g_ml_arg_stk[mark + i], -1, i * 8)
            i += 1
        }
        g_ml_arg_stk.set_len(mark)
        return ml_ensure_ty(mut m, mem, MT_I64)
    }
    if nargs == 0 {
        return ml_const_i64(mut m, (vidx << 1) | 1)
    }
    let mark = g_ml_arg_stk.len()
    var i: i64 = 0
    while i < nargs {
        g_ml_arg_stk.push(ml_ensure_ty(mut m, ml_emit_expr(mut m, g_n_i0[ast_child(args_node, i)]), MT_I64))
        if g_ml_terminated != 0 { g_ml_arg_stk.set_len(mark); return ml_const_i64(mut m, 0) }
        i += 1
    }
    let mem = ml_emit_alloc_struct(mut m, (nargs + 1) * 8)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, mem, ml_const_i64(mut m, vidx), -1, 0)
    i = 0
    while i < nargs {
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_STORE, MT_VOID, MW_I64, -1, mem, g_ml_arg_stk[mark + i], -1, (i + 1) * 8)
        i += 1
    }
    g_ml_arg_stk.set_len(mark)
    ml_ensure_ty(mut m, mem, MT_I64)
}

fn ml_emit_direct_fn_call_sym(mut m: MirMod, ms: i64, vals: Vec[i64]) -> i64 {
    g_ml_has_call = 1
    let fid = ml_queue_fn_sym(mut m, ms)
    let nargs = vals.len()
    var poff: i64 = -1
    var pcnt: i64 = 0
    var fflags: i64 = 0
    var ret_mty: i64 = MT_I64
    if fid >= 0 && fid < g_ml_fid_pmty_off.len() {
        poff = g_ml_fid_pmty_off[fid]
        pcnt = g_ml_fid_pcount[fid]
        fflags = g_ml_fid_flags[fid]
        ret_mty = m.fn_ret_ty[fid]
    } else {
        poff = g_ml_fn_pmty_off.get_or(ms, -1)
        pcnt = g_ml_fn_param_count.get_or(ms, 0)
        if g_ml_throwing_fns.contains(ms) { fflags |= 1 }
        if g_ml_fn_ret_is_ref.contains(ms) { fflags |= 2 }
        if ml_is_pair(g_ml_fn_ret_kind.get_or(ms, LK_SCALAR)) { fflags |= 4 }
        ret_mty = g_ml_fn_ret_mtys.get_or(ms, MT_I64)
    }
    let need_sret = (fflags & 4) != 0
    var need_coerce = need_sret
    if !need_coerce {
        var i: i64 = 0
        while i < nargs {
            let pty = if poff >= 0 && i < pcnt { g_ml_pmty_pool[poff + i] } else { MT_I64 }
            let av: i64 = vals[i]
            if av < 0 || m.vreg_ty[av] != pty { need_coerce = true; break }
            i += 1
        }
    }
    var dst: i64 = -1
    if ret_mty != MT_VOID { dst = mir_new_vreg(mut m, ret_mty) }
    if !need_coerce {
        if fid >= 0 {
            let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL, ret_mty, dst, -1, fid, vals)
        } else {
            let eid = mir_add_ext_sym(mut m, sym_str(ms))
            let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL_EXT, ret_mty, dst, -1, eid, vals)
        }
    } else {
        g_ml_coerced_args.clear()
        var i: i64 = 0
        while i < nargs {
            let pty = if poff >= 0 && i < pcnt { g_ml_pmty_pool[poff + i] } else { MT_I64 }
            g_ml_coerced_args.push(ml_ensure_ty(mut m, vals[i], pty))
            i += 1
        }
        if need_sret {
            g_ml_coerced_args.push(ml_alloc_slot(mut m, 64, 32))
        }
        if fid >= 0 {
            let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL, ret_mty, dst, -1, fid, g_ml_coerced_args)
        } else {
            let eid = mir_add_ext_sym(mut m, sym_str(ms))
            let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL_EXT, ret_mty, dst, -1, eid, g_ml_coerced_args)
        }
    }

    // Check `grace_err_flag` if callee can throw!
    if (fflags & 1) != 0 {
        let g_ef = ml_error_flag(mut m)
        let ef = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, ef, g_ef, -1, -1, 0)
        let err_bb = mir_add_bb(mut m, g_ml_fid)
        let ok_bb = mir_add_bb(mut m, g_ml_fid)
        ml_emit_br_icmp(mut m, CC_NE, ef, ml_const_i64(mut m, 0), err_bb, ok_bb)

        ml_switch_bb(err_bb)
        let callee = if fid >= 0 { g_ml_fid_ast[fid] } else { g_ml_defined_fns.get_or(ms, -1) }
        let err_type = if callee >= 0 { g_n_i3[callee] } else { -1 }
        ml_emit_throw_val(mut m, if dst >= 0 { dst } else { ml_const_i64(mut m, 1) }, err_type)

        ml_switch_bb(ok_bb)
    }

    if dst < 0 { return ml_const_i64(mut m, 0) }
    if g_ml_want_raw_ref == 0 && (fflags & 2) != 0 {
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

fn ml_sync_fid_vecs(fid: i64) {
    while g_ml_fid_sym.len() <= fid {
        g_ml_fid_sym.push(0)
        g_ml_fid_ast.push(-1)
        g_ml_fid_pmty_off.push(-1)
        g_ml_fid_pcount.push(0)
        g_ml_fid_flags.push(0)
    }
}

fn ml_emit_fn_ref_closure_sym(mut m: MirMod, ms: i64) -> i64 {
    var gid: i64 = g_ml_fn_thunk_gid.get_or(ms, -1)
    var tfid: i64 = g_ml_fn_thunk_fid.get_or(ms, -1)
    if tfid < 0 {
        let np = g_ml_fn_param_count.get_or(ms, 0)
        let ms_str = sym_str(ms)
        let tname = str.concat("grace_thunk_", ms_str)
        tfid = mir_add_fn(mut m, tname, np + 1, MT_I64, 0)
        ml_sync_fid_vecs(tfid)
        gid = mir_add_global(mut m, str.concat("gcl_", ms_str), 16, 0)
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
            let pty = ml_fn_param_mty_at_sym(ms, i)
            cargs.push(ml_ensure_ty(mut m, av, pty))
            i += 1
        }
        let target_fid = ml_queue_fn_sym(mut m, ms)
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

fn ml_scan_closure_free_vars(id: i64, mut bound: HashMap, mut seen: HashMap, mut cap_idx: Vec[i64]) {
    if id < 0 { return }
    let k: i64 = g_n_kind[id]
    if k == NK_PATH {
        let sym: i64 = g_n_sym0[id]
        if sym > 0 && !bound.contains(sym) && !seen.contains(sym) {
            let lidx = ml_loc_find_sym(sym)
            if lidx >= 0 {
                seen.insert(sym, 1)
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
        if pat >= 0 { ml_scan_pat_bound_syms(pat, mut bound) }
        else {
            let bsym: i64 = g_n_sym0[id]
            if bsym > 0 { bound.insert(bsym, 1) }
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
        let vsym: i64 = g_n_sym0[id]
        let had = vsym > 0 && bound.contains(vsym)
        if vsym > 0 { bound.insert(vsym, 1) }
        ml_scan_closure_free_vars(g_n_i1[id], mut bound, mut seen, mut cap_idx)
        if !had && vsym > 0 { let _ = bound.remove(vsym) }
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
            ml_scan_pat_bound_syms(g_n_i0[arm], mut bound)
            ml_scan_closure_free_vars(g_n_i1[arm], mut bound, mut seen, mut cap_idx)
            ml_scan_closure_free_vars(g_n_i2[arm], mut bound, mut seen, mut cap_idx)
            i += 1
        }
        return
    }
    if k == NK_CLOSURE {
        var pi: i64 = 0
        while pi < ast_clen(id) { bound.insert(g_n_sym0[ast_child(id, pi)], 1); pi += 1 }
        ml_scan_closure_free_vars(g_n_i0[id], mut bound, mut seen, mut cap_idx)
        return
    }
    if k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE || k == NK_INTERP_STR || k == NK_VIEW ||
        k == NK_VNODE_ELEM || k == NK_VNODE_IF || k == NK_VNODE_FOR
    {
        if k == NK_VNODE_IF || k == NK_VNODE_FOR { ml_scan_closure_free_vars(g_n_i0[id], mut bound, mut seen, mut cap_idx) }
        if k == NK_VNODE_FOR && g_n_sym0[id] > 0 { bound.insert(g_n_sym0[id], 1) }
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
    var bound = HashMap.with_capacity(16)
    var seen = HashMap.with_capacity(16)
    var cap_idx = Vec[i64].with_capacity(8)
    var pi: i64 = 0
    while pi < nparams {
        bound.insert(g_n_sym0[ast_child(expr, pi)], 1)
        pi += 1
    }
    ml_scan_closure_free_vars(body, mut bound, mut seen, mut cap_idx)

    let ncap = cap_idx.len()
    var cap_syms = Vec[i64].with_capacity(ncap)
    var cap_slots = Vec[i64].with_capacity(ncap)
    var cap_kinds = Vec[i64].with_capacity(ncap)
    var cap_mtys = Vec[i64].with_capacity(ncap)
    var cap_vsubs = Vec[i64].with_capacity(ncap)
    var cap_stypes = Vec[i64].with_capacity(ncap)
    var cap_tkinds = Vec[i64].with_capacity(ncap)
    var cap_is_ptrs = Vec[i64].with_capacity(ncap)
    var cap_velems = Vec[i64].with_capacity(ncap)
    var cap_ftags = Vec[i64].with_capacity(ncap)
    var cap_offsets = Vec[i64].with_capacity(ncap)
    var payload_size = 0
    var ci: i64 = 0
    while ci < ncap {
        let li: i64 = cap_idx[ci]
        cap_syms.push(g_ml_loc_sym[li])
        cap_slots.push(g_ml_loc_slot[li])
        cap_kinds.push(g_ml_loc_kind[li])
        let mt = if g_ml_loc_is_ptr[li] != 0 {
            if g_ml_loc_ftag[li] == FT_F32 { MT_F32 } else { ml_lk_to_mty(g_ml_loc_kind[li]) }
        } else { g_ml_loc_mty[li] }
        let sub = g_ml_loc_vsub[li]
        cap_mtys.push(mt)
        cap_vsubs.push(sub)
        cap_offsets.push(payload_size)
        cap_velems.push(g_ml_loc_velem[li])
        if sub == ML_PAIR { payload_size += 64 }
        else if mt == MT_V256 { payload_size += 32 }
        else if mt == MT_V128 { payload_size += 16 }
        else { payload_size += 8 }
        cap_stypes.push(g_ml_loc_stype[li])
        cap_tkinds.push(g_ml_loc_tkinds[li])
        cap_is_ptrs.push(g_ml_loc_is_ptr[li])
        cap_ftags.push(g_ml_loc_ftag[li])
        ci += 1
    }

    // 2. Declare & emit `grace_closure_N(env: ptr, a0: i64, ...) -> i64`
    let cfid = mir_add_fn(mut m, fname, nparams + 1, MT_I64, 0)
    ml_sync_fid_vecs(cfid)

    let s_fid = g_ml_fid
    let s_entry = g_ml_entry_bb
    let s_bb = g_ml_cur_bb
    let s_anc = g_ml_alloca_anchor
    let s_term = g_ml_terminated
    let s_hcall = g_ml_has_call
    let s_throws = g_ml_fn_throws
    let s_rlk = g_ml_fn_ret_lk
    let s_rmty = g_ml_fn_ret_mty
    let s_rftag = g_ml_fn_ret_ftag_cur
    let s_rref = g_ml_fn_ret_is_ref_cur
    let s_arena = g_ml_arena_depth
    let s_lbase = g_ml_loc_base
    let s_dbase = g_ml_drop_base
    let s_dfbase = g_ml_defer_base
    let s_h0 = g_ml_hint_p0
    let s_h1 = g_ml_hint_p1
    let s_s1 = g_ml_hint_s1_sym
    let s_fbody = g_ml_cur_fn_body
    let s_fn_ast = g_ml_fn_ast
    let s_has_ens = g_ml_fn_has_ens
    let s_in_ens = g_ml_in_ens
    let s_non_i64 = g_ml_fn_has_non_i64_loc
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
    g_ml_fn_ret_ftag_cur = FT_I64
    g_ml_fn_ret_is_ref_cur = 0
    g_ml_arena_depth = 0
    g_ml_loc_base = lmark
    g_ml_drop_base = dmark
    g_ml_defer_base = dfmark
    g_ml_hint_p0 = 0
    g_ml_hint_p1 = 0
    g_ml_hint_s1_sym = 0
    g_ml_cur_fn_body = body
    g_ml_fn_ast = -1
    g_ml_fn_has_ens = 0
    g_ml_in_ens = 0
    g_ml_last_block_node = -1
    g_ml_last_block_ftag = FT_I64
    g_ml_fn_has_non_i64_loc = 0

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
        ml_loc_push_all_sym(cap_syms[ci], cslot, ck, cmty, cvsub, cap_stypes[ci], cap_tkinds[ci], cap_velems[ci], 0)
        g_ml_loc_ftag[g_ml_loc_ftag.len() - 1] = cap_ftags[ci]
        if cap_ftags[ci] != FT_I64 { g_ml_fn_has_non_i64_loc = 1 }
        ci += 1
    }

    // Bind closure parameters
    i = 0
    while i < nparams {
        let p = ast_child(expr, i)
        let psym: i64 = g_n_sym0[p]
        let pty: i64 = g_n_i1[p]
        var pkind = ml_infer_type_node_kind(pty)
        if i == 0 && pty < 0 && hint_p0 != 0 { pkind = hint_p0 }
        if i == 1 && pty < 0 && hint_p1 != 0 { pkind = hint_p1 }
        var pstype = ml_resolve_type_struct_in(pty, g_ml_cur_mod)
        if i == 1 && pty < 0 && s_s1 > 0 { pstype = s_s1 }
        let ptk = ml_encode_tuple_type_kinds(pty)
        let pft = ml_ftag_from_type_node(pty)
        var pmty = ml_lk_to_mty(pkind)
        if pkind == LK_FLOAT && pft == FT_F32 { pmty = MT_F32 }
        let pvsub = ml_lk_to_vsub(pkind)
        var pv = ml_ensure_ty(mut m, param_vregs[i], pmty)
        if pkind == LK_SCALAR && ml_ftag_is_narrow(pft) {
            pv = ml_narrow_int_checked(mut m, pv, pft)
        }
        let pslot = ml_value_slot(mut m, pmty, pvsub)
        ml_store_slot(mut m, pslot, pmty, pvsub, pv)
        ml_loc_push_all_sym(psym, pslot, pkind, pmty, pvsub, pstype, ptk, 0, 0)
        if ml_ftag_is_int(pft) {
            g_ml_loc_ftag[g_ml_loc_ftag.len() - 1] = pft
            if pft != FT_I64 { g_ml_fn_has_non_i64_loc = 1 }
        } else if pft == FT_F32 {
            g_ml_loc_ftag[g_ml_loc_ftag.len() - 1] = FT_F32
        }
        let pty_u = ml_unwrap_type_alias(pty)
        if pty_u >= 0 && g_n_kind[pty_u] == NK_TY_REFINED {
            g_ml_loc_ref_ty[g_ml_loc_ref_ty.len() - 1] = pty_u
            ml_emit_refined_check(mut m, pty_u, pv, pkind, pmty, pvsub, pstype, ptk, 0, pft, 0)
        }
        i += 1
    }

    let rv = ml_emit_expr(mut m, body)
    if g_ml_terminated == 0 {
        ml_emit_defers_from(mut m, dfmark, false)
        ml_emit_drops_from_sym(mut m, dmark, 0)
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
    g_ml_fn_ret_ftag_cur = s_rftag
    g_ml_fn_ret_is_ref_cur = s_rref
    g_ml_arena_depth = s_arena
    g_ml_loc_base = s_lbase
    g_ml_drop_base = s_dbase
    g_ml_defer_base = s_dfbase
    g_ml_hint_p0 = s_h0
    g_ml_hint_p1 = s_h1
    g_ml_hint_s1_sym = s_s1
    g_ml_cur_fn_body = s_fbody
    g_ml_fn_ast = s_fn_ast
    g_ml_fn_has_ens = s_has_ens
    g_ml_in_ens = s_in_ens
    g_ml_fn_has_non_i64_loc = s_non_i64
    ml_loc_truncate(lmark)
    ml_drop_truncate(dmark)
    ml_defer_truncate(dfmark)
    if g_ml_loop_cont.len() > loop_mark {
        g_ml_loop_cont.set_len(loop_mark)
        g_ml_loop_exit.set_len(loop_mark)
        g_ml_loop_rslot.set_len(loop_mark)
        g_ml_loop_rmty.set_len(loop_mark)
        g_ml_loop_broke.set_len(loop_mark)
        g_ml_loop_cont_hit.set_len(loop_mark)
        g_ml_loop_dmark.set_len(loop_mark)
        g_ml_loop_defmark.set_len(loop_mark)
    }
    if g_ml_catch_bb.len() > catch_mark {
        g_ml_catch_bb.set_len(catch_mark)
        g_ml_catch_eslot.set_len(catch_mark)
        g_ml_catch_dmark.set_len(catch_mark)
        g_ml_catch_defmark.set_len(catch_mark)
        g_ml_catch_type.set_len(catch_mark)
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
        let sym: i64 = g_n_sym0[e]
        let lidx = ml_loc_find_sym(sym)
        if lidx >= 0 {
            if g_ml_loc_is_ptr[lidx] != 0 {
                return ml_load_slot(mut m, g_ml_loc_slot[lidx], MT_PTR, 0)
            }
            return g_ml_loc_slot[lidx]
        }
        let nid = mod_resolve_local_sym(g_ml_cur_mod, sym)
        if nid >= 0 && g_n_kind[nid] == NK_STATIC {
            let ms = mod_mangle_sym(g_res_mod, g_res_sym)
            let gid = ml_static_id_sym(mut m, ms)
            if gid >= 0 { return ml_const_global(mut m, gid) }
        }
        return -1
    }
    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fsym: i64 = g_n_sym0[e]
        if base >= 0 && g_n_kind[base] == NK_PATH && ml_loc_find_sym(g_n_sym0[base]) < 0 {
            let tmod = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[base])
            if tmod >= 0 {
                let nid = mod_resolve_member_sym(tmod, fsym)
                if nid >= 0 && g_n_kind[nid] == NK_STATIC {
                    let gid = ml_static_id_sym(mut m, mod_mangle_sym(tmod, fsym))
                    if gid >= 0 { return ml_const_global(mut m, gid) }
                }
            }
        }
        let st = ml_infer_expr_stype(base)
        let bv = ml_emit_expr(mut m, base)
        if g_ml_terminated != 0 { return -1 }
        // A name alone is never enough to select an offset. Two layouts
        // may both contain "width", with completely different positions.
        var foff = if st > 0 { g_ml_struct_foff.get_or(ml_pack2(st, fsym), -1) } else { -1 }
        if foff < 0 {
            let idx = sym_parse_tuple_idx(fsym)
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
fn ml_scoped_callback_sym(ms: i64) -> bool {
    if ms <= 0 { return false }
    let f = g_ml_defined_fns.get_or(ms, -1)
    if f < 0 { return false }
    let mid = g_n_mod[f]
    let ksym: i64 = g_mod_key_sym[mid]
    if ksym == SYM_MOD_STD_UI { return ms == mod_mangle_sym(mid, MS_BATCH) }
    if ksym == MS_MOD_THREAD {
        return ms == mod_mangle_sym(mid, MS_SPAWN) ||
            ms == mod_mangle_sym(mid, MS_TP_SUBMIT) ||
            ms == mod_mangle_sym(mid, MS_TP_TRY_SUBMIT)
    }
    ksym == MS_MOD_SYNC_EXT && ms == mod_mangle_sym(mid, MS_ONCE_CALL)
}

fn ml_emit_call_arg_sym(mut m: MirMod, ms: i64, rmask: i64, arg_idx: i64, arg_expr: i64) -> i64 {
    let saved = g_ml_want_raw_ref
    g_ml_want_raw_ref = 0
    var res: i64 = -1
    if arg_idx < 62 && ((rmask >> arg_idx) & 1) != 0 {
        res = ml_emit_ref_expr(mut m, arg_expr)
    } else if g_n_kind[arg_expr] == NK_CLOSURE && ml_scoped_callback_sym(ms) {
        res = ml_emit_closure_val(mut m, arg_expr, g_ml_hint_p0, g_ml_hint_p1, true)
    } else {
        res = ml_emit_expr(mut m, arg_expr)
    }
    g_ml_want_raw_ref = saved
    res
}

fn ml_ty_is_handle_ptr(ty: i64, mid: i64) -> bool {
    if ty < 0 { return false }
    var t = ty
    if g_n_kind[t] == NK_TY_REF { t = g_n_i1[t] }
    if t >= 0 && g_n_kind[t] == NK_TY_REFINED { t = g_n_i0[t] }
    if t < 0 { return false }
    let k: i64 = g_n_kind[t]
    if k == NK_TY_TUPLE || k == NK_TY_FN || k == NK_TY_SLICE || k == NK_TY_ARRAY { return true }
    if ml_resolve_type_struct_in(t, mid) > 0 { return true }
    let pk = ml_infer_type_node_kind(t)
    if pk == LK_SCALAR || pk == LK_BOOL || pk == LK_FLOAT || lk_is_simd(pk) {
        if k == NK_TY_PATH {
            let lsym: i64 = g_n_sym1[t]
            if lsym == MS_NAMED { return true }
            if (sym_flags(lsym) & (SYMF_PRIM_ANY | SYMF_SIMD)) == 0 {
                let nid = mod_resolve_local_sym(mid, lsym)
                if nid >= 0 && g_n_kind[nid] == NK_ENUM {
                    var vi: i64 = 0
                    while vi < ast_clen(nid) {
                        if g_n_i0[ast_child(nid, vi)] > 0 { return true }
                        vi += 1
                    }
                }
            }
        }
        return false
    }
    true
}

fn ml_param_is_ref_slot(ch: i64) -> bool {
    if g_n_i2[ch] != 0 { return false }
    let pty: i64 = g_n_i1[ch]
    if pty >= 0 && g_n_kind[pty] == NK_TY_REF {
        return !ml_ty_is_handle_ptr(pty, g_ml_cur_mod)
    }
    if g_n_i0[ch] == PM_MUT && pty >= 0 {
        let pk = ml_infer_type_node_kind(pty)
        let pst = ml_resolve_type_struct_in(pty, g_ml_cur_mod)
        if pst <= 0 && (pk == LK_SCALAR || pk == LK_BOOL || pk == LK_FLOAT || lk_is_str(pk)) {
            if g_n_kind[pty] == NK_TY_PATH && g_n_sym1[pty] == MS_NAMED { return false }
            return true
        }
    }
    false
}

// ===========================================================================
// 13. Unified View DSL Lowering (`html { ... }` & `ui { ... }`)
// ===========================================================================

fn ml_html_map_island_attr(name: str) -> str {
    if str.eq(name, "name") { return "data-island" }
    if str.eq(name, "wasm") { return "data-wasm" }
    if str.eq(name, "trigger") { return "data-trigger" }
    if str.eq(name, "props") { return "data-props" }
    str.concat(name, "")
}

fn ml_hop_flush(mut sb: StringBuilder) {
    if sb.len() > 0 {
        let chunk = sb.finish()
        sb.clear()
        g_hop_kind.push(HOP_STATIC)
        g_hop_expr.push(-1)
        g_hop_s0.push(chunk)
        g_hop_s1.push("")
    }
}

fn ml_hop_emit(kind: i64, expr_id: i64, s0: str, s1: str) {
    g_hop_kind.push(kind)
    g_hop_expr.push(expr_id)
    g_hop_s0.push(s0)
    g_hop_s1.push(s1)
}

fn ml_html_try_static_lit(e: i64, mut sb: StringBuilder, is_attr: bool) -> bool {
    let ek: i64 = g_n_kind[e]
    if ek == NK_LIT_STR || ek == NK_LIT_CSTR {
        html_escape_into(sb, ast_str0(e))
        return true
    }
    if ek == NK_LIT_INT {
        let sf: i64 = g_n_sym1[e]
        let v: i64 = g_n_i0[e]
        if sf > 0 {
            let ft = ml_ftag_from_sym(sf)
            if ft == FT_U64 && v < 0 {
                let q = bits.udiv(v, 100)
                let r = bits.sub_wrap(v, bits.mul_wrap(q, 100))
                sb.push_i64(q)
                sb.push_byte(48 + r / 10)
                sb.push_byte(48 + r % 10)
                return true
            }
            if ml_ftag_is_narrow(ft) {
                sb.push_i64(ml_const_narrow_val(v, ft))
                return true
            }
        }
        sb.push_i64(v)
        return true
    }
    if ek == NK_LIT_FLOAT {
        sb.push_str(ast_str0(e))
        return true
    }
    if ek == NK_LIT_BOOL && !is_attr {
        if g_n_i0[e] != 0 { sb.push_str("true") } else { sb.push_str("false") }
        return true
    }
    if ek == NK_UNARY && g_n_i0[e] == UOP_NEG {
        let inner: i64 = g_n_i1[e]
        if g_n_kind[inner] == NK_LIT_INT {
            sb.push_i64(0 - g_n_i0[inner])
            return true
        }
    }
    false
}

fn ml_lower_vnode(vn: i64, mut sb: StringBuilder) {
    let k: i64 = g_n_kind[vn]
    if k == NK_VNODE_ELEM {
        let raw_tag = ast_str0(vn)
        let is_island = str.eq(raw_tag, "island")
        var tag: str = raw_tag
        if is_island { tag = "grace-island" }
        let elem_id = ast_str1(vn)
        let nattr: i64 = g_n_i0[vn]
        let cls_node: i64 = g_n_i1[vn]
        let total_kids = ast_clen(vn)

        sb.push_byte(60)
        sb.push_str(tag)

        if str.len(elem_id) > 0 {
            sb.push_str(" id=\"")
            html_escape_into(sb, elem_id)
            sb.push_byte(34)
        }

        var cls_sb = StringBuilder.with_capacity(64)
        if cls_node >= 0 {
            let cs = ast_str0(cls_node)
            if str.len(cs) > 0 { cls_sb.push_str(cs) }
        }
        var dyn_class_expr: i64 = -1
        var has_trigger = false
        var ai: i64 = 0
        while ai < nattr {
            let attr = ast_child(vn, ai)
            let raw_an = ast_str0(attr)
            var an: str = raw_an
            if is_island { an = ml_html_map_island_attr(raw_an) }
            if str.eq(an, "data-trigger") { has_trigger = true }
            if str.eq(an, "class") {
                let av: i64 = g_n_i0[attr]
                if av >= 0 {
                    if g_n_kind[av] == NK_LIT_STR {
                        let s = ast_str0(av)
                        if str.len(s) > 0 {
                            if cls_sb.len() > 0 { cls_sb.push_byte(32) }
                            cls_sb.push_str(s)
                        }
                    } else {
                        dyn_class_expr = av
                    }
                }
            }
            ai += 1
        }

        let static_cls = cls_sb.finish()
        if dyn_class_expr >= 0 {
            ml_hop_flush(sb)
            ml_hop_emit(HOP_DYN_ATTR, dyn_class_expr, "class", static_cls)
        } else if str.len(static_cls) > 0 {
            sb.push_str(" class=\"")
            html_escape_into(sb, static_cls)
            sb.push_byte(34)
        }

        ai = 0
        while ai < nattr {
            let attr = ast_child(vn, ai)
            let raw_an = ast_str0(attr)
            var an: str = raw_an
            if is_island { an = ml_html_map_island_attr(raw_an) }
            if str.eq(an, "class") {
                ai += 1
                continue
            }
            let av: i64 = g_n_i0[attr]
            if av < 0 {
                sb.push_byte(32)
                sb.push_str(an)
            } else if g_n_kind[av] == NK_LIT_BOOL {
                if g_n_i0[av] != 0 {
                    sb.push_byte(32)
                    sb.push_str(an)
                }
            } else if g_n_kind[av] == NK_LIT_STR || g_n_kind[av] == NK_LIT_CSTR {
                let s = ast_str0(av)
                if !(is_island && str.eq(an, "data-props") && str.len(s) == 0) {
                    sb.push_byte(32)
                    sb.push_str(an)
                    sb.push_str("=\"")
                    html_escape_into(sb, s)
                    sb.push_byte(34)
                }
            } else if g_n_kind[av] == NK_LIT_INT {
                sb.push_byte(32)
                sb.push_str(an)
                sb.push_str("=\"")
                sb.push_i64(g_n_i0[av])
                sb.push_byte(34)
            } else {
                ml_hop_flush(sb)
                ml_hop_emit(HOP_DYN_ATTR, av, an, "")
            }
            ai += 1
        }

        if is_island && !has_trigger {
            sb.push_str(" data-trigger=\"visible\"")
        }

        sb.push_byte(62)
        if !is_void_html_tag(tag) {
            var ci: i64 = nattr
            while ci < total_kids {
                ml_lower_vnode(ast_child(vn, ci), sb)
                ci += 1
            }
            sb.push_str("</")
            sb.push_str(tag)
            sb.push_byte(62)
        }
        return
    }

    if k == NK_VNODE_TEXT {
        let e: i64 = g_n_i0[vn]
        if !ml_html_try_static_lit(e, sb, false) {
            ml_hop_flush(sb)
            ml_hop_emit(HOP_DYN_TEXT, e, "", "")
        }
        return
    }

    if k == NK_VNODE_RAW || k == NK_VNODE_COMP {
        let e: i64 = g_n_i0[vn]
        if g_n_kind[e] == NK_LIT_STR || g_n_kind[e] == NK_LIT_CSTR {
            sb.push_str(ast_str0(e))
        } else {
            ml_hop_flush(sb)
            ml_hop_emit(HOP_RAW, e, "", "")
        }
        return
    }

    if k == NK_VNODE_CODE {
        ml_hop_flush(sb)
        ml_hop_emit(HOP_CODE_GRACE, g_n_i0[vn], "", "")
        return
    }

    if k == NK_VNODE_IF {
        let cond: i64 = g_n_i0[vn]
        let then_n: i64 = g_n_i1[vn]
        let total = ast_clen(vn)
        ml_hop_flush(sb)
        ml_hop_emit(HOP_IF_BEGIN, cond, "", "")
        var i: i64 = 0
        while i < then_n {
            ml_lower_vnode(ast_child(vn, i), sb)
            i += 1
        }
        ml_hop_flush(sb)
        if then_n < total {
            ml_hop_emit(HOP_IF_ELSE, -1, "", "")
            while i < total {
                ml_lower_vnode(ast_child(vn, i), sb)
                i += 1
            }
            ml_hop_flush(sb)
        }
        ml_hop_emit(HOP_IF_END, -1, "", "")
        return
    }

    if k == NK_VNODE_FOR {
        let vname = ast_str0(vn)
        let iter_e: i64 = g_n_i0[vn]
        let total = ast_clen(vn)
        ml_hop_flush(sb)
        ml_hop_emit(HOP_FOR_BEGIN, iter_e, vname, "")
        var i: i64 = 0
        while i < total {
            ml_lower_vnode(ast_child(vn, i), sb)
            i += 1
        }
        ml_hop_flush(sb)
        ml_hop_emit(HOP_FOR_END, -1, "", "")
        return
    }

    if k == NK_VNODE_STMT {
        ml_hop_flush(sb)
        ml_hop_emit(HOP_STMT, g_n_i0[vn], "", "")
        return
    }
}

fn ml_lower_html_view(view_node: i64) {
    hop_init()
    var sb = StringBuilder.with_capacity(256)
    let n = ast_clen(view_node)
    var i: i64 = 0
    while i < n {
        ml_lower_vnode(ast_child(view_node, i), sb)
        i += 1
    }
    ml_hop_flush(sb)
}

fn ml_emit_html_view(mut m: MirMod, view_node: i64) -> i64 {
    ml_lower_html_view(view_node)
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

    let hptr = ml_emit_rt_call1(mut m, ML_RT_HTML_WITH_CAP, MT_PTR, ml_const_i64(mut m, cap))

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
            let _ = ml_emit_rt_call3(mut m, ML_RT_HTML_RAW_LEN, MT_VOID, hptr, ml_const_str(mut m, chunk), ml_const_i64(mut m, str.len(chunk)))
        } else if k == HOP_DYN_TEXT {
            let ek = ml_infer_expr_kind(ex)
            let owned = g_ml_infer_owned
            let v = ml_emit_expr(mut m, ex)
            if lk_is_str(ek) {
                let vp = ml_ensure_ty(mut m, v, MT_PTR)
                let _ = ml_emit_rt_call2(mut m, ML_RT_HTML_TEXT, MT_VOID, hptr, vp)
                if owned != 0 && ek == LK_OWNED_STR { ml_emit_drop_ptr_val_sym(mut m, vp, ML_RT_STR_FREE, 0) }
            } else if ek == LK_FLOAT {
                let fv = ml_to_f64_numeric(mut m, v, ek)
                let text = ml_emit_rt_call2(mut m, ML_RT_STR_FROM_F64, MT_PTR, fv, ml_const_i64(mut m, -1))
                let _ = ml_emit_rt_call2(mut m, ML_RT_HTML_RAW, MT_VOID, hptr, text)
                ml_emit_drop_ptr_val_sym(mut m, text, ML_RT_STR_FREE, 0)
            } else if ek == LK_BOOL {
                let _ = ml_emit_rt_call2(mut m, ML_RT_HTML_BOOL, MT_VOID, hptr, ml_ensure_ty(mut m, v, MT_I64))
            } else if ek == LK_SCALAR && ml_infer_expr_ftag(ex) == FT_U64 {
                let text = ml_emit_rt_call1(mut m, ML_RT_STR_FROM_U64, MT_PTR, ml_ensure_ty(mut m, v, MT_I64))
                let _ = ml_emit_rt_call2(mut m, ML_RT_HTML_RAW, MT_VOID, hptr, text)
                ml_emit_drop_ptr_val_sym(mut m, text, ML_RT_STR_FREE, 0)
            } else {
                let _ = ml_emit_rt_call2(mut m, ML_RT_HTML_I64, MT_VOID, hptr, ml_ensure_ty(mut m, v, MT_I64))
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
                let _ = ml_emit_rt_call3(mut m, ML_RT_HTML_RAW_LEN, MT_VOID, hptr, ml_const_str(mut m, sp_an), ml_const_i64(mut m, str.len(sp_an)))
                ml_emit_jmp(mut m, off_bb)
                ml_switch_bb(off_bb)
            } else {
                var open_sb = StringBuilder.with_capacity(32)
                open_sb.push_byte(32)
                open_sb.push_str(aname)
                open_sb.push_str("=\"")
                if str.len(pfx) > 0 { html_escape_into(mut open_sb, pfx) }
                let open_s = open_sb.finish()
                let _ = ml_emit_rt_call3(mut m, ML_RT_HTML_RAW_LEN, MT_VOID, hptr, ml_const_str(mut m, open_s), ml_const_i64(mut m, str.len(open_s)))
                if lk_is_str(ek) {
                    let vp = ml_ensure_ty(mut m, v, MT_PTR)
                    if str.len(pfx) > 0 {
                        let space = mir_add_bb(mut m, g_ml_fid)
                        let ready = mir_add_bb(mut m, g_ml_fid)
                        let n = ml_emit_rt_call1(mut m, ML_RT_STR_LEN, MT_I64, vp)
                        ml_emit_br(mut m, n, space, ready)
                        ml_switch_bb(space)
                        let _ = ml_emit_rt_call3(mut m, ML_RT_HTML_RAW_LEN, MT_VOID, hptr, ml_const_str(mut m, " "), ml_const_i64(mut m, 1))
                        ml_emit_jmp(mut m, ready)
                        ml_switch_bb(ready)
                    }
                    let _ = ml_emit_rt_call2(mut m, ML_RT_HTML_TEXT, MT_VOID, hptr, vp)
                    if owned != 0 && ek == LK_OWNED_STR { ml_emit_drop_ptr_val_sym(mut m, vp, ML_RT_STR_FREE, 0) }
                } else if ek == LK_SCALAR && ml_infer_expr_ftag(ex) == FT_U64 {
                    let text = ml_emit_rt_call1(mut m, ML_RT_STR_FROM_U64, MT_PTR, ml_ensure_ty(mut m, v, MT_I64))
                    let _ = ml_emit_rt_call2(mut m, ML_RT_HTML_RAW, MT_VOID, hptr, text)
                    ml_emit_drop_ptr_val_sym(mut m, text, ML_RT_STR_FREE, 0)
                } else {
                    let _ = ml_emit_rt_call2(mut m, ML_RT_HTML_I64, MT_VOID, hptr, ml_ensure_ty(mut m, v, MT_I64))
                }
                let _ = ml_emit_rt_call3(mut m, ML_RT_HTML_RAW_LEN, MT_VOID, hptr, ml_const_str(mut m, "\""), ml_const_i64(mut m, 1))
            }
        } else if k == HOP_RAW || k == HOP_CODE_GRACE {
            let ek = ml_infer_expr_kind(ex)
            let owned = g_ml_infer_owned
            let vp = ml_ensure_ty(mut m, ml_emit_expr(mut m, ex), MT_PTR)
            let sym = if k == HOP_CODE_GRACE { ML_RT_HTML_CODE_GRACE } else { ML_RT_HTML_RAW }
            let _ = ml_emit_rt_call2(mut m, sym, MT_VOID, hptr, vp)
            if owned != 0 && ek == LK_OWNED_STR { ml_emit_drop_ptr_val_sym(mut m, vp, ML_RT_STR_FREE, 0) }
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
            ml_emit_drops_from_sym(mut m, if_dmarks[top], 0)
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
            ml_emit_drops_from_sym(mut m, dm, 0)
            ml_drop_truncate(dm)
            ml_loc_truncate(lm)
            ml_emit_jmp(mut m, dbb)
            if he == 0 {
                ml_switch_bb(ebb)
                ml_emit_jmp(mut m, dbb)
            }
            ml_switch_bb(dbb)
        } else if k == HOP_FOR_BEGIN {
            let vsym = sym_intern_str(op_s0.get(i))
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
                ml_loc_push_sym(vsym, slot, LK_SCALAR, 0)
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
                ml_bind_element(mut m, ex, col_v, ck, cur, vsym)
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
            ml_emit_drops_from_sym(mut m, dm, 0)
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

    let result = ml_emit_rt_call1(mut m, ML_RT_HTML_FINISH, MT_PTR, hptr)
    let _ = ml_emit_rt_call1(mut m, ML_RT_HTML_FREE, MT_VOID, hptr)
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
    let tks = ml_infer_expr_tkinds(expr)
    if tks > 0 {
        let ar = ml_fn_tk_arity(sym_str(tks))
        if ar >= 0 { return ar }
    }
    if ml_ui_event_kind(name) == LK_UI_EVENT { return 0 }
    1
}

fn ml_ui_style_id(mut m: MirMod, style: i64, expr: i64) -> i64 {
    let mid = g_mod_by_key.get_or("std.ui_pure", -1)
    if mid < 0 { return ml_error(mut m, expr, "UI styles require std.ui_pure") }
    let ps = mod_mangle_sym(mid, MS_PURE_STYLE)
    let offset = g_ml_struct_foff.get_or(ml_pack2(ps, SYM_ID), -1)
    if offset < 0 { return ml_error(mut m, expr, "missing PureStyle.id") }
    let id = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_LOAD, MT_I64, MW_I64, id, style, -1, -1, offset)
    id
}

// Build nested elements in preorder in the same PureUiNode. A saved cursor
// identifies the parent even if the children resize the backing vectors.
fn ml_emit_ui_element(mut m: MirMod, vn: i64, parent: i64) -> i64 {
    let nattr: i64 = g_n_i0[vn]
    let cls_node: i64 = g_n_i1[vn]
    let tag_v = ml_const_ast_str0(mut m, vn)
    let eid_v = ml_const_ast_str1(mut m, vn)
    let cls_v = if cls_node >= 0 { ml_const_ast_str0(mut m, cls_node) } else { ml_const_sym_str(mut m, 0) }
    var el = parent
    var cursor = -1
    if parent < 0 {
        el = ml_emit_rt_call3(mut m, ML_RT_UI_ELEM, MT_PTR, tag_v, eid_v, cls_v)
    } else {
        cursor = ml_emit_rt_call4(mut m, ML_RT_UI_BEGIN_CHILD, MT_I64, parent, tag_v, eid_v, cls_v)
    }

    var ai: i64 = 0
    while ai < nattr {
        let attr = ast_child(vn, ai)
        let av: i64 = g_n_i0[attr]
        let an_v = ml_const_ast_str0(mut m, attr)
        if av < 0 {
            let _ = ml_emit_rt_call3(mut m, ML_RT_UI_SET_PROP_BOOL, MT_VOID, el, an_v, ml_const_i64(mut m, 1))
        } else {
            let ak = ml_infer_expr_kind(av)
            let val = if g_n_kind[av] == NK_CLOSURE {
                ml_emit_closure_val(mut m, av, ml_ui_event_kind(ast_str0(attr)), LK_SCALAR, false)
            } else { ml_emit_expr(mut m, av) }
            if g_ml_terminated != 0 { return -1 }
            if lk_is_str(ak) {
                let _ = ml_emit_rt_call3(mut m, ML_RT_UI_SET_PROP_STR, MT_VOID, el, an_v, ml_ensure_ty(mut m, val, MT_PTR))
                ml_release_text_temp(mut m, av, val)
            } else if ak == LK_BOOL {
                let _ = ml_emit_rt_call3(mut m, ML_RT_UI_SET_PROP_BOOL, MT_VOID, el, an_v, ml_ensure_ty(mut m, val, MT_I64))
            } else if ak == LK_FLOAT {
                let _ = ml_emit_rt_call3(mut m, ML_RT_UI_SET_PROP_F64, MT_VOID, el, an_v, ml_ensure_ty(mut m, val, MT_F64))
            } else if ak == LK_UI_STYLE {
                let sid = ml_ui_style_id(mut m, val, av)
                let _ = ml_emit_rt_call2(mut m, ML_RT_UI_SET_STYLE, MT_VOID, el, sid)
            } else if ak == LK_FN {
                let arity = ml_ui_callback_arity(av, ast_str0(attr))
                let _ = ml_emit_rt_call4(mut m, ML_RT_UI_SET_PROP_FN, MT_VOID, el, an_v, ml_ensure_ty(mut m, val, MT_I64), ml_const_i64(mut m, arity))
            } else if ak == LK_SCALAR && ml_infer_expr_ftag(av) == FT_U64 {
                let text = ml_emit_rt_call1(mut m, ML_RT_STR_FROM_U64, MT_PTR, ml_ensure_ty(mut m, val, MT_I64))
                let _ = ml_emit_rt_call3(mut m, ML_RT_UI_SET_PROP_STR, MT_VOID, el, an_v, text)
                ml_emit_drop_ptr_val_sym(mut m, text, ML_RT_STR_FREE, 0)
            } else {
                let _ = ml_emit_rt_call3(mut m, ML_RT_UI_SET_PROP_I64, MT_VOID, el, an_v, ml_ensure_ty(mut m, val, MT_I64))
            }
        }
        ai += 1
    }
    var ci: i64 = nattr
    let nch = ast_clen(vn)
    while ci < nch && g_ml_terminated == 0 {
        ml_emit_ui_node_into(mut m, el, ast_child(vn, ci))
        ci += 1
    }
    if parent >= 0 && g_ml_terminated == 0 {
        let _ = ml_emit_rt_call2(mut m, ML_RT_UI_END_CHILD, MT_VOID, el, cursor)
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
        if ek == LK_UINODE {
            let _ = ml_emit_rt_call2(mut m, ML_RT_UI_APPEND_CHILD, MT_VOID, parent, val)
            // append_child has copied the component tree. Never consume a
            // caller's named node or a component returning a borrowed alias.
            if owned && (g_n_kind[ex] == NK_CALL || g_n_kind[ex] == NK_METHOD_CALL || g_n_kind[ex] == NK_VIEW) {
                ml_emit_drop_ptr_val_sym(mut m, val, ML_RT_UI_FREE, 0)
            }
        } else if lk_is_str(ek) {
            let _ = ml_emit_rt_call2(mut m, ML_RT_UI_APPEND_TEXT, MT_VOID, parent, ml_ensure_ty(mut m, val, MT_PTR))
            ml_release_text_temp(mut m, ex, val)
        } else if ek == LK_FLOAT {
            let fv = ml_to_f64_numeric(mut m, val, ek)
            let text = ml_emit_rt_call2(mut m, ML_RT_STR_FROM_F64, MT_PTR, fv, ml_const_i64(mut m, -1))
            let _ = ml_emit_rt_call2(mut m, ML_RT_UI_APPEND_TEXT, MT_VOID, parent, text)
            ml_emit_drop_ptr_val_sym(mut m, text, ML_RT_STR_FREE, 0)
        } else if ek == LK_BOOL {
            let _ = ml_emit_rt_call2(mut m, ML_RT_UI_APPEND_BOOL, MT_VOID, parent, val)
        } else if ek == LK_SCALAR && ml_infer_expr_ftag(ex) == FT_U64 {
            let text = ml_emit_rt_call1(mut m, ML_RT_STR_FROM_U64, MT_PTR, ml_ensure_ty(mut m, val, MT_I64))
            let _ = ml_emit_rt_call2(mut m, ML_RT_UI_APPEND_TEXT, MT_VOID, parent, text)
            ml_emit_drop_ptr_val_sym(mut m, text, ML_RT_STR_FREE, 0)
        } else {
            let _ = ml_emit_rt_call2(mut m, ML_RT_UI_APPEND_I64, MT_VOID, parent, ml_ensure_ty(mut m, val, MT_I64))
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
        ml_emit_drops_from_sym(mut m, dm, 0)
        ml_drop_truncate(dm)
        ml_loc_truncate(lm)
        ml_emit_jmp(mut m, dbb)
        ml_switch_bb(ebb)
        while i < total { ml_emit_ui_node_into(mut m, parent, ast_child(vn, i)); i += 1 }
        ml_emit_drops_from_sym(mut m, dm, 0)
        ml_drop_truncate(dm)
        ml_loc_truncate(lm)
        ml_emit_jmp(mut m, dbb)
        ml_switch_bb(dbb)
        return
    }
    if k == NK_VNODE_FOR {
        let iter: i64 = g_n_i0[vn]
        let vsym: i64 = g_n_sym0[vn]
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
        if range { ml_loc_push_sym(vsym, slot, LK_SCALAR, 0) }
        else { ml_bind_element(mut m, iter, collection, ck, cur, vsym) }
        var i = 0
        while i < ast_clen(vn) { ml_emit_ui_node_into(mut m, parent, ast_child(vn, i)); i += 1 }
        ml_emit_drops_from_sym(mut m, dm, 0)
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
    let frag = ml_emit_rt_call0(mut m, ML_RT_UI_FRAGMENT, MT_PTR)
    var i: i64 = 0
    while i < n { ml_emit_ui_node_into(mut m, frag, ast_child(view_node, i)); i += 1 }
    frag
}

// Module declarations are indexed before lowering. Only calls and function-address
// uses enqueue a body. This keeps unrelated runtime facilities out of the image.

fn ml_error(mut m: MirMod, e: i64, why: str) -> i64 {
    diag_error("native_lowering", why, g_n_start[e], g_n_end[e], "")
    if g_ml_terminated != 0 { return -1 }
    ml_const_i64(mut m, 0)
}

fn ml_queue_fn_sym(mut m: MirMod, name_sym: i64) -> i64 {
    let existing = g_ml_sym_to_fid.get_or(name_sym, -1)
    if existing >= 0 { return existing }
    let sym = g_ml_runtime.get_or(name_sym, name_sym)
    if sym != name_sym {
        let prior = g_ml_sym_to_fid.get_or(sym, -1)
        if prior >= 0 {
            g_ml_sym_to_fid.insert(name_sym, prior)
            return prior
        }
    }
    let f = g_ml_defined_fns.get_or(sym, -1)
    if f < 0 { return -1 }
    let flags = g_n_i0[f]
    var mf = 0
    if (flags & FN_INLINE) != 0 { mf |= MF_INLINE }
    if (flags & FN_NOINLINE) != 0 { mf |= MF_NOINLINE }
    if (flags & FN_HOT) != 0 { mf |= MF_HOT }
    if (flags & FN_COLD) != 0 { mf |= MF_COLD }
    if (flags & FN_EXPORT) != 0 { mf |= MF_EXPORT }
    if g_ast_tail_fns.contains(f) { mf |= MF_TAIL_CALLER }
    let ret_lk = g_ml_fn_ret_kind.get_or(sym, LK_SCALAR)
    let is_pair = ml_is_pair(ret_lk)
    let sret = if is_pair { 1 } else { 0 }
    let pcnt = g_ml_fn_param_count.get_or(sym, 0)
    let fid = mir_add_fn(mut m, sym_str(sym), pcnt + sret, g_ml_fn_ret_mtys.get_or(sym, MT_VOID), mf)
    ml_sync_fid_vecs(fid)
    g_ml_fid_sym[fid] = sym
    g_ml_fid_ast[fid] = f
    g_ml_fid_pmty_off[fid] = g_ml_fn_pmty_off.get_or(sym, -1)
    g_ml_fid_pcount[fid] = pcnt
    var ff: i64 = 0
    if g_ml_throwing_fns.contains(sym) { ff |= 1 }
    if g_ml_fn_ret_is_ref.contains(sym) { ff |= 2 }
    if is_pair { ff |= 4 }
    g_ml_fid_flags[fid] = ff
    g_ml_sym_to_fid.insert(sym, fid)
    if sym != name_sym { g_ml_sym_to_fid.insert(name_sym, fid) }
    let raw_sym: i64 = g_n_sym0[f]
    if g_mod_is_rt[g_n_mod[f]] != 0 && sym_starts_with_grace(raw_sym) {
        m.fn_name_map.insert(sym_str(raw_sym), fid)
        g_ml_sym_to_fid.insert(raw_sym, fid)
    }
    fid
}

pub fn ml_queue_fn(mut m: MirMod, name: str) -> i64 {
    ml_queue_fn_sym(mut m, sym_intern_str(name))
}

fn ml_declare_fn(f: i64, owner_sym: i64) {
    let mid = g_n_mod[f]
    let raw_sym: i64 = g_n_sym0[f]
    let fflags: i64 = g_n_i0[f]
    let external = (fflags & FN_EXTERN) != 0
    if !external && g_n_i2[f] < 0 { return }
    var sym: i64 = 0
    if external {
        sym = raw_sym
    } else if owner_sym > 0 {
        sym = sym_concat_und(owner_sym, raw_sym)
        g_ml_owner.insert(sym, owner_sym)
        g_ml_impl_mth.insert(ml_pack2(owner_sym, raw_sym), sym)
        if raw_sym == SYM_DROP { g_ml_struct_drop_fn.insert(owner_sym, sym) }
    } else {
        sym = mod_mangle_sym(mid, raw_sym)
    }
    if !external {
        g_ml_defined_fns.insert(sym, f)
        if (fflags & FN_SERVER) != 0 { g_ml_has_server_fn = 1 }
        if (fflags & FN_EXPORT) != 0 {
            if g_link_platform == NATIVE_WEB && (fflags & FN_SERVER) != 0 {
                diag_error("server_export", "cannot export a server function to the browser", g_n_start[f], g_n_end[f], "")
            } else { g_ml_exports.push(sym) }
        }
        if g_mod_is_rt[mid] != 0 && sym_starts_with_grace(raw_sym) {
            g_ml_runtime.insert(raw_sym, sym)
        }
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
    if rst > 0 { g_ml_fn_ret_stype.insert(sym, rst) }
    if rtup > 0 { g_ml_fn_ret_tkinds.insert(sym, rtup) }
    if ve != 0 {
        g_ml_fn_ret_velem.insert(sym, ve); rk = LK_FLAT_VEC
        if ve >= FT_U8 && ve <= FT_U64 { g_ml_any_int_flat_vec = 1 }
    }
    if rty >= 0 && g_n_kind[rty] == NK_TY_REF {
        g_ml_fn_ret_borrowed.insert(sym, 1)
        if !ml_ty_is_handle_ptr(rty, mid) { g_ml_fn_ret_is_ref.insert(sym, 1) }
    }
    if sym == SYM_MAIN && rmt == MT_VOID { rmt = MT_I64 }
    if external { g_ml_ext_fn_ret_lk.insert(sym, rk) }
    else if rk == LK_STR && !g_ml_fn_ret_borrowed.contains(sym) { g_ml_str_fns.push(sym) }
    else if rk == LK_UINODE && !g_ml_fn_ret_borrowed.contains(sym) && ml_fn_returns_owned(f, LK_UINODE) { g_ml_ui_owned.insert(sym, 1) }
    g_ml_fn_ret_kind.insert(sym, rk)
    g_ml_fn_ret_mtys.insert(sym, rmt)
    let rft = ml_ftag_from_type_node(rty)
    if !external && ml_ftag_is_int(rft) && rft != FT_I64 { g_ml_fn_ret_ftag.insert(sym, rft) }

    let cl = ast_clen(f)
    let pmty_start = g_ml_pmty_pool.len()
    var mask: i64 = 0
    var take_mask: i64 = 0
    var take_str_mask: i64 = 0
    var np: i64 = 0
    var i: i64 = 0
    while i < cl {
        let p = ast_child(f, i)
        if g_n_kind[p] == NK_PARAM {
            let ty = g_n_i1[p]
            var mt = ml_type_node_to_mty(ty)
            if mt == MT_VOID { mt = MT_I64 }
            let is_ref = ml_param_is_ref_slot(p)
            if is_ref && np < 62 { mask = mask | (1 << np) }
            if g_n_i0[p] == PM_TAKE && np < 62 {
                take_mask = take_mask | (1 << np)
                if np == 0 && g_n_i2[p] != 0 { g_ml_take_self_mths.insert(raw_sym, 1) }
                if lk_is_str(ml_infer_type_node_kind(ty)) { take_str_mask = take_str_mask | (1 << np) }
            }
            if g_n_i2[p] != 0 || is_ref { mt = MT_PTR }
            g_ml_pmty_pool.push(mt)
            np += 1
        }
        i += 1
    }
    if mask != 0 { g_ml_fn_ref_mask.insert(sym, mask) }
    if take_mask != 0 { g_ml_fn_take_mask.insert(sym, take_mask) }
    if take_str_mask != 0 { g_ml_fn_take_str_mask.insert(sym, take_str_mask) }
    g_ml_fn_param_count.insert(sym, np)
    if np > 0 { g_ml_fn_pmty_off.insert(sym, pmty_start) }
}

fn ml_layout_struct(it: i64, st_sym: i64) {
    let packed = (g_n_i0[it] & STRUCT_PACKED) != 0
    if (g_n_i0[it] & STRUCT_COPY) != 0 { g_ml_struct_is_copy.insert(st_sym, 1) }
    var off = 0
    var align = 1
    let nf = ast_clen(it)
    g_ml_struct_flen.insert(st_sym, nf)
    var i = 0
    while i < nf {
        let f = ast_child(it, i)
        let key = ml_pack2(st_sym, g_n_sym0[f])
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
        if ml_ftag_is_int(tag) && tag != FT_I64 { g_ml_any_non_i64_field = 1 }
        g_ml_struct_fkind.insert(key, ml_infer_type_node_kind(ty))
        let st = ml_resolve_type_struct_in(ty, g_ml_cur_mod)
        let ve = ml_velem_from_type_in(ty, g_ml_cur_mod)
        if st > 0 { g_ml_struct_fstype.insert(key, st) }
        if ve != 0 {
            g_ml_struct_fvelem.insert(key, ve); g_ml_struct_fkind.insert(key, LK_FLAT_VEC)
            if ve >= FT_U8 && ve <= FT_U64 { g_ml_any_int_flat_vec = 1 }
        }
        off += size
        i += 1
    }
    g_ml_struct_size.insert(st_sym, (off + align - 1) & -align)
    g_ml_struct_align.insert(st_sym, align)
}

fn ml_prescan(root: i64) {
    let nitems = ast_clen(root)
    var i = 0
    while i < nitems {
        let it = ast_child(root, i)
        let mid = g_n_mod[it]
        g_ml_cur_mod = mid
        let k = g_n_kind[it]
        let raw_sym: i64 = g_n_sym0[it]
        if k == NK_FN {
            ml_declare_fn(it, 0)
        } else if k == NK_CONST {
            let sym = mod_mangle_sym(mid, raw_sym)
            let e = g_n_i1[it]
            var cft = ml_ftag_from_type_node(g_n_i0[it])
            if g_n_i0[it] < 0 && e >= 0 && g_n_kind[e] == NK_LIT_INT && g_n_sym1[e] > 0 {
                let lft = ml_ftag_from_sym(g_n_sym1[e])
                if ml_ftag_is_int(lft) { cft = lft }
            }
            if ml_ftag_is_int(cft) && cft != FT_I64 { g_ml_const_ftag.insert(sym, cft) }
            if e >= 0 {
                let ek: i64 = g_n_kind[e]
                if ek == NK_LIT_INT || ek == NK_LIT_CHAR || ek == NK_LIT_BYTE {
                    var cv: i64 = g_n_i0[e]
                    if ml_ftag_is_narrow(cft) { cv = ml_const_narrow_val(cv, cft) }
                    g_ml_const_i64.insert(sym, cv)
                    g_ml_const_kind.insert(sym, if cft == FT_F64 || cft == FT_F32 { CE_FLOAT } else { CE_INT })
                } else if ek == NK_LIT_BOOL {
                    g_ml_const_i64.insert(sym, g_n_i0[e])
                    g_ml_const_kind.insert(sym, CE_BOOL)
                } else if ek == NK_LIT_FLOAT {
                    g_ml_const_i64.insert(sym, g_n_i0[e])
                    g_ml_const_kind.insert(sym, CE_FLOAT)
                } else if ek == NK_LIT_STR || ek == NK_LIT_CSTR {
                    g_ml_const_str_sym.insert(sym, e)
                    g_ml_const_kind.insert(sym, CE_STR)
                } else {
                    g_ml_const_decl.insert(sym, it)
                    g_ml_const_list.push(it)
                }
            }
        } else if k == NK_STATIC {
            let sym = mod_mangle_sym(mid, raw_sym)
            let ty = g_n_i0[it]
            g_ml_static_decl.insert(sym, it)
            let lk = ml_infer_type_node_kind(ty)
            g_ml_static_kind.insert(sym, lk)
            g_ml_static_mty.insert(sym, ml_lk_to_mty(lk))
            let sft = ml_ftag_from_type_node(ty)
            if ml_ftag_is_int(sft) && sft != FT_I64 { g_ml_static_ftag.insert(sym, sft) }
            let st = ml_resolve_type_struct_in(ty, mid)
            let ve = ml_velem_from_type_in(ty, mid)
            if st > 0 { g_ml_static_stype.insert(sym, st) }
            if ve != 0 {
                g_ml_static_velem.insert(sym, ve); g_ml_static_kind.insert(sym, LK_FLAT_VEC)
                if ve >= FT_U8 && ve <= FT_U64 { g_ml_any_int_flat_vec = 1 }
            }
        } else if k == NK_STRUCT {
            ml_layout_struct(it, mod_mangle_sym(mid, raw_sym))
        } else if k == NK_ENUM {
            let sym = mod_mangle_sym(mid, raw_sym)
            let nv = ast_clen(it)
            var j = 0
            while j < nv {
                let v = ast_child(it, j)
                let vsym: i64 = g_n_sym0[v]
                let key = ml_pack2(sym, vsym)
                g_ml_var_tag.insert(key, j)
                g_ml_var_arity.insert(key, g_n_i0[v])
                if !g_ml_var_fb_enum.contains(vsym) { g_ml_var_fb_enum.insert(vsym, sym) }
                j += 1
            }
            if j == 2 && g_n_i0[ast_child(it, 0)] == 0 && g_n_i0[ast_child(it, 1)] > 0 {
                g_ml_enum_niche.insert(sym, 1)
            }
        } else if k == NK_IMPL || k == NK_EXTERN {
            var target: i64 = 0
            var ui_kind = LK_SCALAR
            if k == NK_IMPL {
                target = mod_mangle_sym(mid, raw_sym)
                let nid = mod_resolve_local_sym(mid, raw_sym)
                if nid >= 0 && g_n_kind[nid] == NK_STRUCT { target = mod_mangle_sym(g_res_mod, g_res_sym) }
                let mks: i64 = g_mod_key_sym[mid]
                if mks == SYM_MOD_STD_UI || (mks == SYM_MOD_STD_WEB && raw_sym == SYM_UINODE) {
                    ui_kind = ml_lk_from_sym(raw_sym)
                }
            }
            var j = 0
            let nm = ast_clen(it)
            while j < nm {
                let member = ast_child(it, j)
                if ui_kind != LK_SCALAR && g_n_i2[member] < 0 {
                    let usym = ml_ui_sym_id(ui_kind, g_n_sym0[member])
                    if usym > 0 { g_ml_ui_methods.insert(usym, member) }
                } else { ml_declare_fn(member, target) }
                j += 1
            }
        }
        i += 1
    }
    // Evaluate all non-literal `const` initializers once functions & structs are registered.
    i = 0
    while i < g_ml_const_list.len() {
        let it: i64 = g_ml_const_list[i]
        let mid: i64 = g_n_mod[it]
        let sym = mod_mangle_sym(mid, g_n_sym0[it])
        if !g_ml_const_kind.contains(sym) {
            g_ml_cur_mod = mid
            g_ce_steps = 0
            g_ce_err_msg = ""
            g_ce_var_sym.clear()
            g_ce_var_kind.clear()
            g_ce_var_val.clear()
            ml_ce_eval_const_decl(sym, it, 0)
            if g_ce_kind == CE_ERR {
                diag_error(
                    "const_eval",
                    str.concat("cannot evaluate constant `", str.concat(ast_str0(it), str.concat("` at compile time: ", g_ce_err_msg))),
                    g_n_start[it], g_n_end[it],
                    "use a compile-time constant expression"
                )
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
            let sym: i64 = g_ml_str_fns[i]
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
    let fsym = if fid < g_ml_fid_sym.len() { g_ml_fid_sym[fid] } else { sym_intern_str(m.fn_names.get(fid)) }
    g_ml_fn_sym = fsym
    g_ml_fn_ast = -1
    g_ml_fn_has_ens = 0
    g_ml_in_ens = 0
    g_ml_fn_ret_mty = m.fn_ret_ty[fid]
    g_ml_fn_ret_lk = g_ml_fn_ret_kind.get_or(fsym, LK_SCALAR)
    g_ml_fn_ret_ftag_cur = if g_ml_fn_ret_ftag.len() != 0 { g_ml_fn_ret_ftag.get_or(fsym, FT_I64) } else { FT_I64 }
    g_ml_fn_has_non_i64_loc = 0
    let ff = if fid < g_ml_fid_flags.len() { g_ml_fid_flags[fid] } else { 0 }
    g_ml_fn_ret_is_ref_cur = if (ff & 2) != 0 { 1 } else { 0 }
    g_ml_fn_throws = if (ff & 1) != 0 { 1 } else { 0 }
    g_ml_arena_depth = 0
    g_ml_want_raw_ref = 0
    ml_loc_truncate(0)
    ml_drop_truncate(0)
    ml_defer_truncate(0)
    g_ml_cur_ret_gen += 1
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
    g_ml_cur_fn_body = body
    ml_scan_returned_vars(body)
    let owner = g_ml_owner.get_or(g_ml_fn_sym, 0)
    let np = m.fn_nparams[fid]
    let poff = if fid < g_ml_fid_pmty_off.len() { g_ml_fid_pmty_off[fid] } else { -1 }
    let pcnt = if fid < g_ml_fid_pcount.len() { g_ml_fid_pcount[fid] } else { 0 }
    g_ml_call_args.clear()
    var i = 0
    while i < np {
        let mt = if poff >= 0 && i < pcnt { g_ml_pmty_pool[poff + i] } else { MT_I64 }
        let v = mir_new_vreg(mut m, mt)
        g_ml_alloca_anchor = mir_emit(mut m, g_ml_cur_bb, MOP_ARG, mt, 0, v, -1, -1, -1, i)
        g_ml_call_args.push(v)
        i += 1
    }
    var has_ens: i64 = 0
    if !test_body {
        let rty: i64 = ml_unwrap_type_alias(g_n_i1[f])
        if rty >= 0 && g_n_kind[rty] == NK_TY_REFINED && g_n_i1[rty] >= 0 { has_ens = 1 }
    }
    var has_ref_param: i64 = 0
    var j = 0
    i = 0
    let fcl = ast_clen(f)
    while i < fcl {
        let p = ast_child(f, i)
        let pk: i64 = g_n_kind[p]
        if pk == NK_PARAM && j < np {
            let ty = g_n_i1[p]
            var kind = ml_infer_type_node_kind(ty)
            let is_take_p = g_n_i0[p] == PM_TAKE
            if is_take_p && kind == LK_STR { kind = LK_OWNED_STR }
            let st = if g_n_i2[p] != 0 { owner } else { ml_resolve_type_struct_in(ty, g_ml_cur_mod) }
            let refslot = if ml_param_is_ref_slot(p) { 1 } else { 0 }
            let pv0: i64 = g_ml_call_args[j]
            let mt = m.vreg_ty[pv0]
            let sub = ml_lk_to_vsub(kind)
            let pft = ml_ftag_from_type_node(ty)
            let pv = if refslot == 0 && kind == LK_SCALAR && ml_ftag_is_narrow(pft) {
                ml_narrow_int_checked(mut m, pv0, pft)
            } else { pv0 }
            let slot = ml_value_slot(mut m, mt, sub)
            ml_store_slot(mut m, slot, mt, sub, pv)
            let pve = ml_velem_from_type_in(ty, g_ml_cur_mod)
            if pve >= FT_U8 && pve <= FT_U64 { g_ml_any_int_flat_vec = 1 }
            let psym: i64 = g_n_sym0[p]
            ml_loc_push_all_sym(psym, slot, kind, mt, sub, st, ml_encode_tuple_type_kinds(ty), pve, refslot)
            if ml_ftag_is_int(pft) {
                g_ml_loc_ftag[g_ml_loc_ftag.len() - 1] = pft
                if pft != FT_I64 { g_ml_fn_has_non_i64_loc = 1 }
            } else if pft == FT_F32 {
                g_ml_loc_ftag[g_ml_loc_ftag.len() - 1] = FT_F32
            }
            let ty_u = ml_unwrap_type_alias(ty)
            if ty_u >= 0 && g_n_kind[ty_u] == NK_TY_REFINED {
                g_ml_loc_ref_ty[g_ml_loc_ref_ty.len() - 1] = ty_u
                has_ref_param = 1
            }
            if is_take_p && !ml_ret_var_has(psym) {
                let sdrop = ml_struct_drop_sym_id(st)
                if sdrop > 0 {
                    ml_drop_push_ex(psym, LK_STRUCT_DROP, slot, sdrop, -1, 1)
                } else if ml_drop_sym_id(kind) > 0 {
                    ml_drop_push_ex(psym, kind, slot, 0, -1, 1)
                }
            }
            j += 1
        } else if pk == NK_CLAUSE_ENS {
            if g_chk_ran == 0 || g_ens_unproved_fns.contains(f) { has_ens = 1 }
        }
        i += 1
    }
    g_ml_fn_ast = if test_body { -1 } else { f }
    g_ml_fn_has_ens = has_ens
    g_ml_in_ens = 0
    if has_ref_param != 0 && g_ml_terminated == 0 {
        var pi: i64 = 0
        while pi < g_ml_loc_ref_ty.len() && g_ml_terminated == 0 {
            let rty: i64 = g_ml_loc_ref_ty[pi]
            if rty >= 0 {
                let pmt: i64 = g_ml_loc_mty[pi]
                let psub: i64 = g_ml_loc_vsub[pi]
                let pval = ml_load_slot(mut m, g_ml_loc_slot[pi], pmt, psub)
                ml_emit_refined_check(mut m, rty, pval, g_ml_loc_kind[pi], pmt, psub, g_ml_loc_stype[pi], g_ml_loc_tkinds[pi], g_ml_loc_velem[pi], g_ml_loc_ftag[pi], g_ml_loc_is_ptr[pi])
            }
            pi += 1
        }
    }
    if !test_body && (g_n_i0[f] & FN_HAS_REQ) != 0 {
        let is_pub = (g_n_i0[f] & (FN_PUB | FN_EXPORT)) != 0
        let need_rt_req = is_pub || g_req_unproved_fns.contains(f) || !g_req_called_fns.contains(f)
        if need_rt_req {
            i = 0
            while i < fcl && g_ml_terminated == 0 {
                let ch = ast_child(f, i)
                if g_n_kind[ch] == NK_CLAUSE_REQ {
                    let cond = ml_emit_expr(mut m, g_n_i0[ch])
                    if g_ml_terminated == 0 {
                        let ok_bb = mir_add_bb(mut m, g_ml_fid)
                        let fail_bb = mir_add_bb(mut m, g_ml_fid)
                        ml_emit_br(mut m, cond, ok_bb, fail_bb)
                        ml_switch_bb(fail_bb)
                        let msg = str.concat("precondition failed in `", str.concat(ast_str0(f), str.concat("` at ", ast_format_loc(g_n_start[ch]))))
                        ml_emit_trap(mut m, "precondition_failed", msg)
                        ml_switch_bb(ok_bb)
                    }
                }
                i += 1
            }
        }
    }
    if g_ml_has_server_fn != 0 && g_link_platform != NATIVE_WEB && g_ml_fn_sym == SYM_MAIN {
        ast_ensure_strs()
        mir_rpc_register(mut m, root)
    }
    var result = if g_ml_fn_ret_is_ref_cur != 0 { ml_emit_ref_expr(mut m, body) } else { ml_emit_expr(mut m, body) }
    if g_ml_terminated == 0 {
        var ret_e = body
        if ret_e >= 0 && g_n_kind[ret_e] == NK_BLOCK { ret_e = g_n_i0[ret_e] }
        if g_ml_fn_ret_is_ref_cur == 0 && !g_ml_fn_ret_borrowed.contains(g_ml_fn_sym) && ret_e >= 0 {
            let rst = g_ml_fn_ret_stype.get_or(g_ml_fn_sym, 0)
            if rst > 0 && g_ml_struct_is_copy.contains(rst) {
                let rek: i64 = g_n_kind[ret_e]
                if rek == NK_PATH || rek == NK_FIELD_ACCESS {
                    result = ml_emit_copy_struct_clone(mut m, result, rst, false)
                }
            }
        }
        let skip = if ret_e >= 0 && g_n_kind[ret_e] == NK_PATH { g_n_sym0[ret_e] } else { 0 }
        ml_emit_drops_from_sym(mut m, g_ml_drop_base, skip)
        ml_emit_ret_ok(mut m, result)
    }
    ml_finalize_fn_blocks(mut m, fid)
}

fn ml_test_main(mut m: MirMod, root: i64) {
    let fid = mir_add_fn(mut m, "main", 0, MT_I64, MF_EXPORT)
    ml_sync_fid_vecs(fid)
    g_ml_fid_sym[fid] = SYM_MAIN
    g_ml_sym_to_fid.insert(SYM_MAIN, fid)
    ml_begin_fn(mut m, fid)
    if g_ml_has_server_fn != 0 && g_link_platform != NATIVE_WEB {
        ast_ensure_strs()
        mir_rpc_register(mut m, root)
    }
    var i = 0
    var count = 0
    while i < ast_clen(root) {
        let it = ast_child(root, i)
        if g_n_kind[it] == NK_TEST {
            let sym_s = str.concat("__grace_test_", str.from_i64(count))
            let sym = sym_intern_str(sym_s)
            g_ml_defined_fns.insert(sym, it)
            let tfid = mir_add_fn(mut m, sym_s, 0, MT_VOID, 0)
            ml_sync_fid_vecs(tfid)
            g_ml_fid_sym[tfid] = sym
            g_ml_fid_ast[tfid] = it
            g_ml_sym_to_fid.insert(sym, tfid)
            let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_CALL, MT_VOID, -1, -1, tfid, g_ml_empty_args)
            let _ = ml_emit_rt_call1(mut m, ML_RT_PRINTLN_STR, MT_VOID, ml_const_str(mut m, str.concat("  ok: ", ast_str0(it))))
            count += 1
        }
        i += 1
    }
    let _ = ml_emit_rt_call1(mut m, ML_RT_PRINTLN_STR, MT_VOID, ml_const_str(mut m, str.concat("test result: ok. ", str.concat(str.from_i64(count), " passed; 0 failed"))))
    ml_emit_ret_ok(mut m, ml_const_i64(mut m, 0))
    ml_finalize_fn_blocks(mut m, fid)
}

fn ml_reserve_mir_mod(mut m: MirMod, ast_nodes: i64) {
    if ast_nodes <= 60000 { return }
    let est_in = if ast_nodes > 400000 { ast_nodes } else { ast_nodes / 2 }
    let est_bb = est_in / 6
    let est_aux = est_in / 4
    let est_fn = est_in / 256 + 64
    m.fn_flags.reserve(est_fn)
    m.fn_nparams.reserve(est_fn)
    m.fn_ret_ty.reserve(est_fn)
    m.fn_entry_bb.reserve(est_fn)
    m.fn_bb_first.reserve(est_fn)
    m.fn_bb_last.reserve(est_fn)
    m.fn_bb_count.reserve(est_fn)
    m.fn_vreg_count.reserve(est_fn)
    m.fn_frame_size.reserve(est_fn)
    m.fn_param_vregs_start.reserve(est_fn)
    m.fn_param_vregs.reserve(est_fn * 3)
    m.bb_first.reserve(est_bb)
    m.bb_last.reserve(est_bb)
    m.bb_fn.reserve(est_bb)
    m.bb_fn_prev.reserve(est_bb)
    m.bb_fn_next.reserve(est_bb)
    m.bb_dead.reserve(est_bb)
    m.bb_loop_depth.reserve(est_bb)
    m.in_op.reserve(est_in)
    m.in_ty.reserve(est_in)
    m.in_sub.reserve(est_in)
    m.in_dst.reserve(est_in)
    m.in_a.reserve(est_in)
    m.in_b.reserve(est_in)
    m.in_c.reserve(est_in)
    m.in_imm.reserve(est_in)
    m.in_bb.reserve(est_in)
    m.in_prev.reserve(est_in)
    m.in_next.reserve(est_in)
    m.in_dead.reserve(est_in)
    m.in_aux_start.reserve(est_in)
    m.in_aux_len.reserve(est_in)
    m.aux_a.reserve(est_aux)
    m.aux_b.reserve(est_aux)
    m.vreg_ty.reserve(est_in)
    m.vreg_def.reserve(est_in)
}

pub fn mir_lower_module(mod_node: i64, checked_arith: bool, is_test_runner: bool) -> MirMod {
    ml_init()
    g_ml_checked_arith = if checked_arith { 1 } else { 0 }
    var m = mir_new()
    ml_reserve_mir_mod(mut m, g_n_kind.len())
    ml_prescan(mod_node)
    if is_test_runner { ml_test_main(mut m, mod_node) }
    else { let _ = ml_queue_fn_sym(mut m, SYM_MAIN) }
    let _ = ml_queue_fn_sym(mut m, ML_RT_RT_INIT)
    var i = 0
    while i < g_ml_exports.len() {
        let _ = ml_queue_fn_sym(mut m, g_ml_exports[i])
        i += 1
    }
    var fid = 0
    while fid < m.fn_names.len() {
        var f: i64 = -1
        if fid < g_ml_fid_ast.len() { f = g_ml_fid_ast[fid] }
        else { f = g_ml_defined_fns.get_or(sym_intern_str(m.fn_names.get(fid)), -1) }
        if f >= 0 && m.fn_entry_bb[fid] < 0 { ml_lower_body(mut m, fid, f, mod_node) }
        fid += 1
    }
    // Keep canonical module names throughout lowering. Once calls point to
    // MIR IDs, publish exactly the declared names at the export boundary.
    i = 0
    while i < g_ml_exports.len() {
        let sym: i64 = g_ml_exports[i]
        let f = g_ml_defined_fns.get_or(sym, -1)
        let name = ast_str0(f)
        let id = g_ml_sym_to_fid.get_or(sym, -1)
        let prior = mir_find_fn(m, name)
        if prior >= 0 && prior != id {
            diag_error("duplicate_export", str.concat("duplicate exported function ", name), g_n_start[f], g_n_end[f], "")
        } else if id >= 0 {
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
// Uses a zero-allocation flat-stack + O(1) direct-indexed `g_nll_slot[sym]`.

fn ml_nll_can_early_drop(dk: i64) -> bool {
    dk == LK_OWNED_STR || dk == LK_VEC || dk == LK_STACK_VEC ||
        dk == LK_FLAT_VEC || dk == LK_STACK_FLAT_VEC ||
        dk == LK_BYTES || dk == LK_STACK_BYTES ||
        dk == LK_HASHMAP || dk == LK_HASHSET || dk == LK_STRMAP ||
        dk == LK_BITSET || dk == LK_DEQUE || dk == LK_HEAP ||
        dk == LK_SB || dk == LK_STRVEC || dk == LK_DICT ||
        dk == LK_JSON || dk == LK_JSON_BUILDER || dk == LK_REGEX
}

fn ml_nll_expr_may_drop(e: i64) -> bool {
    if e < 0 { return false }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT || k == NK_LIT_BOOL || k == NK_LIT_FLOAT ||
        k == NK_LIT_STR || k == NK_LIT_CSTR || k == NK_LIT_CHAR ||
        k == NK_LIT_BYTE || k == NK_LIT_TAGSTR ||
        k == NK_PATH || k == NK_FIELD_ACCESS || k == NK_CAST ||
        k == NK_CLOSURE || k == NK_TUPLE || k == NK_IS ||
        k == NK_IF || k == NK_MATCH
    {
        return false
    }
    if k == NK_BINARY { return g_n_i0[e] == BOP_ADD }
    if k == NK_UNARY { return g_n_i0[e] == UOP_TAKE }
    if k == NK_INDEX {
        let bk = ml_infer_expr_kind(g_n_i0[e])
        return bk == LK_STRVEC || bk == LK_DICT
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let csym: i64 = g_n_sym0[cal]
            if ml_loc_find_sym(csym) < 0 {
                let ext = g_ml_ext_fn_ret_lk.get_or(csym, -1)
                if ext >= 0 { return ml_drop_sym_id(ext) > 0 }
                let nid = mod_resolve_local_sym(g_ml_cur_mod, csym)
                if nid >= 0 && g_n_kind[nid] == NK_FN {
                    let ms = mod_mangle_sym(g_res_mod, g_res_sym)
                    let rk = g_ml_fn_ret_kind.get_or(ms, LK_SCALAR)
                    if ml_drop_sym_id(rk) > 0 { return true }
                    if g_ml_struct_drop_fn.len() > 0 {
                        let rst = g_ml_fn_ret_stype.get_or(ms, 0)
                        if rst > 0 && ml_struct_drop_sym_id(rst) > 0 { return true }
                    }
                    return false
                }
            }
        }
        return false
    }
    if k == NK_METHOD_CALL {
        let msym: i64 = g_n_sym0[e]
        if (sym_flags(msym) & (SYMF_MTH_RET_INT | SYMF_MTH_RET_BOOL)) != 0 { return false }
        let r: i64 = g_n_i0[e]
        if r >= 0 && g_n_kind[r] == NK_PATH {
            let rsym: i64 = g_n_sym0[r]
            if (sym_flags(rsym) & SYMF_STD_INTRINSIC) != 0 && rsym != SYM_RT { return false }
            let li = ml_loc_find_sym(rsym)
            if li >= 0 {
                let lk = g_ml_loc_kind[li]
                if lk_is_vec(lk) || lk == LK_HASHMAP || lk == LK_HASHSET || lk == LK_STRMAP || lk == LK_BITSET || lk == LK_DEQUE || lk == LK_HEAP {
                    return false
                }
            } else {
                let tmod = mod_resolve_alias_sym(g_ml_cur_mod, rsym)
                if tmod >= 0 {
                    let nid = mod_resolve_member_sym(tmod, msym)
                    if nid >= 0 && g_n_kind[nid] == NK_FN {
                        let ms = mod_mangle_sym(tmod, msym)
                        let rk = g_ml_fn_ret_kind.get_or(ms, LK_SCALAR)
                        if ml_drop_sym_id(rk) > 0 { return true }
                        if g_ml_struct_drop_fn.len() > 0 {
                            let rst = g_ml_fn_ret_stype.get_or(ms, 0)
                            if rst > 0 && ml_struct_drop_sym_id(rst) > 0 { return true }
                        }
                        return false
                    }
                }
            }
        }
        return true
    }
    if k == NK_STRUCT_LIT { return g_ml_struct_drop_fn.len() > 0 }
    true
}

fn ml_is_json_parse_call(e: i64) -> bool {
    if e < 0 || g_n_kind[e] != NK_METHOD_CALL || ast_clen(e) != 1 { return false }
    if g_n_sym0[e] != SYM_PARSE { return false }
    let target = native_std_symbol("grace_json___parse_owned")
    if str.len(target) == 0 || !g_ml_defined_fns.contains(sym_intern_str(target)) { return false }
    let r = g_n_i0[e]
    if r < 0 { return false }
    if g_n_kind[r] == NK_PATH {
        let rsym: i64 = g_n_sym0[r]
        if ml_loc_find_sym(rsym) >= 0 { return false }
        let mid = mod_resolve_alias_sym(g_ml_cur_mod, rsym)
        if mid >= 0 {
            let mks: i64 = g_mod_key_sym[mid]
            return mks == SYM_MOD_STD_JSON || mks == SYM_MOD_STD_JSON_PURE
        }
        let nid = mod_resolve_local_sym(g_ml_cur_mod, rsym)
        if nid >= 0 && g_n_kind[nid] == NK_STRUCT {
            let mks: i64 = g_mod_key_sym[g_res_mod]
            return (mks == SYM_MOD_STD_JSON && g_res_sym == SYM_JSONDOC) ||
                (mks == SYM_MOD_STD_JSON_PURE && g_res_sym == SYM_PURE_JSONDOC)
        }
        return rsym == SYM_JSONDOC
    }
    if g_n_kind[r] == NK_FIELD_ACCESS && g_n_kind[g_n_i0[r]] == NK_PATH {
        let mid = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[g_n_i0[r]])
        if mid >= 0 {
            let mks: i64 = g_mod_key_sym[mid]
            let fsym: i64 = g_n_sym0[r]
            return (mks == SYM_MOD_STD_JSON && fsym == SYM_JSONDOC) ||
                (mks == SYM_MOD_STD_JSON_PURE && fsym == SYM_PURE_JSONDOC)
        }
    }
    false
}

fn ml_nll_mark(sym: i64, stmt_idx: i64) {
    if sym <= 0 || sym >= g_nll_slot.len() { return }
    let slot: i64 = g_nll_slot[sym]
    if slot < 0 { return }
    if stmt_idx < 0 { g_nll_pin[slot] = 1 }
    else { g_nll_lu[slot] = stmt_idx }
}

fn ml_nll_pin_returned_paths(e: i64) {
    if e < 0 { return }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH {
        ml_nll_mark(g_n_sym0[e], -1)
    } else if k == NK_FIELD_ACCESS || k == NK_INDEX {
        ml_nll_pin_returned_paths(g_n_i0[e])
    } else if k == NK_BLOCK {
        ml_nll_pin_returned_paths(g_n_i0[e])
    } else if k == NK_IF {
        ml_nll_pin_returned_paths(g_n_i1[e])
        ml_nll_pin_returned_paths(g_n_i2[e])
    } else if k == NK_MATCH {
        var ai: i64 = 0
        while ai < ast_clen(e) {
            ml_nll_pin_returned_paths(g_n_i2[ast_child(e, ai)])
            ai += 1
        }
    } else if k == NK_BINARY && g_n_i0[e] == BOP_COALESCE {
        ml_nll_pin_returned_paths(g_n_i1[e])
        ml_nll_pin_returned_paths(g_n_i2[e])
    }
}

fn ml_nll_safe_mod_call(r: i64) -> bool {
    if r < 0 || g_n_kind[r] != NK_PATH { return false }
    let rsym: i64 = g_n_sym0[r]
    if ml_loc_find_sym(rsym) >= 0 { return false }
    let mid = mod_resolve_alias_sym(g_ml_cur_mod, rsym)
    if mid < 0 { return false }
    (ml_mth_fl(g_mod_key_sym[mid]) & MF_NLL_SAFE_MOD) != 0
}

fn ml_nll_scan_node(id: i64, stmt_idx: i64) {
    if id < 0 { return }
    let k: i64 = g_n_kind[id]
    if k == NK_PATH {
        ml_nll_mark(g_n_sym0[id], stmt_idx)
        return
    }
    if k == NK_LIT_INT || k == NK_LIT_STR || k == NK_LIT_BOOL || k == NK_LIT_FLOAT ||
        k == NK_LIT_CHAR || k == NK_LIT_BYTE || k == NK_LIT_CSTR || k == NK_LIT_BSTR ||
        k == NK_LIT_TAGSTR || k == NK_CONTINUE
    {
        return
    }
    if k == NK_BINARY {
        ml_nll_scan_node(g_n_i1[id], stmt_idx)
        ml_nll_scan_node(g_n_i2[id], stmt_idx)
        return
    }
    if k == NK_INDEX || k == NK_RANGE || k == NK_CATCH {
        ml_nll_scan_node(g_n_i0[id], stmt_idx)
        ml_nll_scan_node(g_n_i1[id], stmt_idx)
        return
    }
    if k == NK_FIELD_ACCESS || k == NK_CAST || k == NK_IS || k == NK_TRY ||
        k == NK_BECOME || k == NK_COMPTIME || k == NK_STMT_EXPR || k == NK_LOOP
    {
        ml_nll_scan_node(g_n_i0[id], stmt_idx)
        return
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[id]
        let msym: i64 = g_n_sym0[id]
        let is_raw_mem = r >= 0 && g_n_kind[r] == NK_PATH &&
            (g_n_sym0[r] == SYM_MEM || g_n_sym0[r] == SYM_SYS || g_n_sym0[r] == SYM_ATOMIC)
        let is_json_p = msym == SYM_PARSE && ml_is_json_parse_call(id)
        let is_safe_mod = ml_nll_safe_mod_call(r)
        var has_mut_arg = false
        let cl = ast_clen(id)
        var ai: i64 = 0
        while ai < cl {
            if g_n_i1[ast_child(id, ai)] != 0 { has_mut_arg = true; break }
            ai += 1
        }
        let is_borrow_arg = is_raw_mem || has_mut_arg || !is_safe_mod ||
            (!is_json_p && msym == SYM_PARSE)
        if (ml_mth_fl(msym) & MF_NLL_BORROW_RECV) != 0 {
            ml_nll_scan_node(r, -1)
        } else {
            ml_nll_scan_node(r, stmt_idx)
        }
        var i: i64 = 0
        while i < cl {
            let ch = ast_child(id, i)
            let av: i64 = g_n_i0[ch]
            if is_borrow_arg || g_n_i1[ch] != 0 {
                ml_nll_scan_node(av, -1)
            } else {
                ml_nll_scan_node(av, stmt_idx)
            }
            i += 1
        }
        return
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[id]
        // Any arbitrary user function call may stash a shallow container header
        // into a `mut` parameter, a global, or its returned struct. Only known
        // non-aliasing print builtins leave arguments unpinned.
        let non_aliasing = cal >= 0 && g_n_kind[cal] == NK_PATH && (ml_mth_fl(g_n_sym0[cal]) & MF_NLL_PRINT_FN) != 0
        ml_nll_scan_node(cal, stmt_idx)
        var i: i64 = 0
        let cl = ast_clen(id)
        while i < cl {
            let ch = ast_child(id, i)
            let av: i64 = g_n_i0[ch]
            if !non_aliasing || g_n_i1[ch] != 0 {
                ml_nll_scan_node(av, -1)
            } else {
                ml_nll_scan_node(av, stmt_idx)
            }
            i += 1
        }
        return
    }
    if k == NK_ASSIGN {
        let t: i64 = g_n_i1[id]
        let v: i64 = g_n_i2[id]
        if t >= 0 && g_n_kind[t] == NK_PATH { ml_nll_mark(g_n_sym0[t], -1) }
        if v >= 0 && g_n_kind[v] == NK_PATH { ml_nll_mark(g_n_sym0[v], -1) }
        ml_nll_pin_returned_paths(v)
        ml_nll_scan_node(t, stmt_idx)
        ml_nll_scan_node(v, stmt_idx)
        return
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        let by_ref = g_n_i2[id] != 0 || (g_n_i0[id] >= 0 && g_n_kind[g_n_i0[id]] == NK_TY_REF)
        if by_ref {
            ml_nll_scan_node(g_n_i1[id], -1)
        } else {
            ml_nll_pin_returned_paths(g_n_i1[id])
            ml_nll_scan_node(g_n_i1[id], stmt_idx)
        }
        return
    }
    if k == NK_BLOCK {
        var i: i64 = 0
        let cl = ast_clen(id)
        while i < cl { ml_nll_scan_node(ast_child(id, i), stmt_idx); i += 1 }
        ml_nll_scan_node(g_n_i0[id], stmt_idx)
        return
    }
    if k == NK_IF {
        ml_nll_scan_node(g_n_i0[id], stmt_idx)
        ml_nll_scan_node(g_n_i1[id], stmt_idx)
        ml_nll_scan_node(g_n_i2[id], stmt_idx)
        return
    }
    if k == NK_WHILE || k == NK_FOR {
        ml_nll_scan_node(g_n_i0[id], stmt_idx)
        ml_nll_scan_node(g_n_i1[id], stmt_idx)
        return
    }
    if k == NK_UNARY {
        let op: i64 = g_n_i0[id]
        if op == UOP_TAKE || op == UOP_MUT {
            ml_nll_pin_returned_paths(g_n_i1[id])
        }
        ml_nll_scan_node(g_n_i1[id], stmt_idx)
        return
    }
    if k == NK_RETURN || k == NK_THROW || k == NK_BREAK {
        ml_nll_pin_returned_paths(g_n_i0[id])
        ml_nll_scan_node(g_n_i0[id], stmt_idx)
        return
    }
    if k == NK_STMT_ASSERT || k == NK_STMT_CHECK {
        ml_nll_scan_node(g_n_i0[id], stmt_idx)
        ml_nll_scan_node(g_n_i1[id], stmt_idx)
        return
    }
    if k == NK_STMT_DEFER {
        // Pin all locals referenced inside `defer`/`errdefer` until block exit!
        ml_nll_scan_node(g_n_i0[id], -1)
        return
    }
    if k == NK_HANDLE || k == NK_WITH {
        ml_nll_scan_node(g_n_i0[id], stmt_idx)
        var i: i64 = 0
        while i < ast_clen(id) {
            ml_nll_scan_node(ast_child(id, i), -1)
            i += 1
        }
        return
    }
    if k == NK_MATCH {
        ml_nll_scan_node(g_n_i0[id], stmt_idx)
        var i: i64 = 0
        while i < ast_clen(id) {
            let arm = ast_child(id, i)
            ml_nll_scan_node(g_n_i1[arm], stmt_idx)
            ml_nll_scan_node(g_n_i2[arm], stmt_idx)
            i += 1
        }
        return
    }
    if k == NK_VNODE_ELEM || k == NK_VNODE_IF || k == NK_VNODE_FOR {
        if k == NK_VNODE_IF || k == NK_VNODE_FOR {
            ml_nll_scan_node(g_n_i0[id], stmt_idx)
        }
        var j: i64 = 0
        while j < ast_clen(id) { ml_nll_scan_node(ast_child(id, j), stmt_idx); j += 1 }
        return
    }
    if k == NK_VATTR || k == NK_VNODE_TEXT || k == NK_VNODE_RAW || k == NK_VNODE_COMP || k == NK_VNODE_CODE || k == NK_VNODE_STMT {
        ml_nll_scan_node(g_n_i0[id], stmt_idx)
        return
    }
    if k == NK_INTERP_STR || k == NK_ARRAY_LIT || k == NK_TUPLE || k == NK_STRUCT_LIT || k == NK_VIEW {
        let pin_elems = k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE
        var i: i64 = 0
        while i < ast_clen(id) {
            let ch = ast_child(id, i)
            let ev = if g_n_kind[ch] == NK_ARG { g_n_i0[ch] } else { ch }
            if pin_elems { ml_nll_pin_returned_paths(ev) }
            ml_nll_scan_node(ev, stmt_idx)
            i += 1
        }
        return
    }
    if k == NK_CLOSURE || k == NK_HANDLER || k == NK_FN {
        if k == NK_CLOSURE {
            ml_nll_scan_node(g_n_i0[id], -1)
        } else if k == NK_FN {
            ml_nll_scan_node(g_n_i2[id], -1)
        } else {
            var i: i64 = 0
            while i < ast_clen(id) { ml_nll_scan_node(ast_child(id, i), -1); i += 1 }
        }
    }
}

// Safely transfers ownership of a last-use, non-pinned local `LK_OWNED_STR`
// (which this block was already scheduled to `grace_str_free`) directly into
// `PureJsonDoc.__parse_owned`, eliminating a full input copy and halving peak RSS.
fn ml_try_emit_json_parse_owned(mut m: MirMod, e: i64, dm: i64, stmt_idx: i64, is_tail: bool) -> i64 {
    if g_ml_drop_kind.len() <= dm { return -1 }
    if !ml_is_json_parse_call(e) { return -1 }
    let arg = g_n_i0[ast_child(e, 0)]
    if arg < 0 || g_n_kind[arg] != NK_PATH { return -1 }
    let asym: i64 = g_n_sym0[arg]
    if ml_ret_var_has(asym) { return -1 }
    var di: i64 = g_ml_drop_kind.len() - 1
    while di >= dm {
        if g_ml_drop_kind[di] == LK_OWNED_STR && g_ml_drop_sym[di] == asym {
            if g_ml_drop_pin[di] != 0 { return -1 }
            if !is_tail && g_ml_drop_lu[di] != stmt_idx { return -1 }
            let v = ml_emit_expr(mut m, arg)
            if g_ml_terminated != 0 { return -1 }
            ml_store_slot(mut m, g_ml_drop_slot[di], MT_PTR, 0, ml_zero_val(mut m, MT_PTR, 0))
            g_ml_drop_kind[di] = 0
            return ml_emit_rt_call1(mut m, ML_RT_JSON_PARSE_OWNED, MT_PTR, v)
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

    let nll_base = g_nll_sym.len()
    var has_droppable: i64 = 0
    var i: i64 = 0
    while i < n {
        let st = ast_child(blk, i)
        let sk: i64 = g_n_kind[st]
        if sk == NK_STMT_LET || sk == NK_STMT_VAR {
            let bsym: i64 = g_n_sym0[st]
            if bsym > 0 && bsym != SYM_UNDERSCORE {
                if bsym >= g_nll_slot.len() { ml_ensure_sym_arrays() }
                let ex: i64 = g_nll_slot[bsym]
                if ex >= nll_base {
                    g_nll_pin[ex] = 1
                } else {
                    let slot = g_nll_sym.len()
                    g_nll_sym.push(bsym)
                    g_nll_lu.push(-1)
                    g_nll_pin.push(0)
                    g_nll_slot[bsym] = slot
                }
                if has_droppable == 0 && !ml_ret_var_has(bsym) && g_n_i2[st] == 0 {
                    let ty_a: i64 = g_n_i0[st]
                    if (ty_a < 0 || g_n_kind[ty_a] != NK_TY_REF) && ml_nll_expr_may_drop(g_n_i1[st]) {
                        has_droppable = 1
                    }
                }
            }
        }
        i += 1
    }
    let tail = g_n_i0[blk]
    var tail_json_owned = false
    var nll_end = g_nll_sym.len()
    if has_droppable != 0 {
        i = 0
        while i < n {
            let st = ast_child(blk, i)
            let sk: i64 = g_n_kind[st]
            if sk == NK_STMT_LET || sk == NK_STMT_VAR {
                let by_ref = g_n_i2[st] != 0 || (g_n_i0[st] >= 0 && g_n_kind[g_n_i0[st]] == NK_TY_REF)
                if by_ref { ml_nll_scan_node(g_n_i1[st], -1) }
                else { ml_nll_pin_returned_paths(g_n_i1[st]) }
            }
            ml_nll_scan_node(st, i)
            i += 1
        }
        if tail >= 0 {
            tail_json_owned = !want_ref && ml_is_json_parse_call(tail)
            if tail_json_owned {
                let jarg = g_n_i0[ast_child(tail, 0)]
                if jarg >= 0 && g_n_kind[jarg] == NK_PATH {
                    ml_nll_mark(g_n_sym0[jarg], n)
                } else {
                    ml_nll_scan_node(tail, -1)
                }
            } else {
                ml_nll_scan_node(tail, -1)
            }
        }
        // Clear g_nll_slot before lowering statements so nested blocks reuse it!
        var si = nll_base
        while si < nll_end {
            g_nll_slot[g_nll_sym[si]] = -1
            si += 1
        }
    } else if nll_end > nll_base {
        var si = nll_base
        while si < nll_end {
            g_nll_slot[g_nll_sym[si]] = -1
            si += 1
        }
        g_nll_sym.set_len(nll_base)
        g_nll_lu.set_len(nll_base)
        g_nll_pin.set_len(nll_base)
        nll_end = nll_base
    }

    i = 0
    while i < n && g_ml_terminated == 0 {
        ml_emit_stmt_nll(mut m, ast_child(blk, i), dm, i, nll_base, nll_end)
        if g_ml_terminated == 0 && g_ml_drop_kind.len() > dm {
            // Early non-lexical drop of any pure container owned by this block whose last use was `i`!
            var di: i64 = g_ml_drop_kind.len() - 1
            while di >= dm {
                let dk: i64 = g_ml_drop_kind[di]
                if dk != 0 && g_ml_drop_pin[di] == 0 && g_ml_drop_lu[di] == i && ml_nll_can_early_drop(dk) {
                    ml_emit_drop_one_sym(mut m, dk, g_ml_drop_slot[di], g_ml_drop_sfn[di])
                    g_ml_drop_kind[di] = 0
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
                v = ml_try_emit_json_parse_owned(mut m, tail, dm, n, true)
            }
            if v < 0 && g_ml_terminated == 0 {
                v = ml_emit_expr(mut m, tail)
            }
        }
    }
    if g_ml_terminated == 0 && tail >= 0 {
        g_ml_last_block_node = blk
        g_ml_last_block_ftag = ml_infer_expr_ftag(tail)
    }
    if g_ml_terminated == 0 {
        let skip = if tail >= 0 && g_n_kind[tail] == NK_PATH { g_n_sym0[tail] } else { 0 }
        ml_emit_defers_from(mut m, df, false)
        ml_emit_drops_from_sym(mut m, dm, skip)
    }
    if nll_end > nll_base {
        g_nll_sym.set_len(nll_base)
        g_nll_lu.set_len(nll_base)
        g_nll_pin.set_len(nll_base)
    }
    ml_loc_truncate(lm)
    ml_drop_truncate(dm)
    ml_defer_truncate(df)
    v
}

fn ml_nll_lookup_slot(sym: i64, nll_base: i64, nll_end: i64) -> i64 {
    var i: i64 = nll_base
    while i < nll_end {
        if g_nll_sym[i] == sym { return i }
        i += 1
    }
    -1
}

fn ml_infer_vec_velem_from_pushes(node: i64, var_sym: i64) -> i64 {
    if node < 0 || var_sym <= 0 { return 0 }
    let k: i64 = g_n_kind[node]
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[node]
        if g_n_sym0[node] == SYM_PUSH && ast_clen(node) == 1 && r >= 0 && g_n_kind[r] == NK_PATH && g_n_sym0[r] == var_sym {
            let arg = g_n_i0[ast_child(node, 0)]
            if ml_infer_expr_kind(arg) == LK_FLOAT { return FT_F64 }
            return 0
        }
        var ci: i64 = 0
        while ci < ast_clen(node) {
            let v = ml_infer_vec_velem_from_pushes(g_n_i0[ast_child(node, ci)], var_sym)
            if v != 0 { return v }
            ci += 1
        }
        return ml_infer_vec_velem_from_pushes(r, var_sym)
    }
    if k == NK_BLOCK {
        var ci: i64 = 0
        while ci < ast_clen(node) {
            let v = ml_infer_vec_velem_from_pushes(ast_child(node, ci), var_sym)
            if v != 0 { return v }
            ci += 1
        }
        return ml_infer_vec_velem_from_pushes(g_n_i0[node], var_sym)
    }
    if k == NK_STMT_EXPR || k == NK_STMT_DEFER || k == NK_RETURN || k == NK_TRY || k == NK_COMPTIME || k == NK_LOOP {
        return ml_infer_vec_velem_from_pushes(g_n_i0[node], var_sym)
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        return ml_infer_vec_velem_from_pushes(g_n_i1[node], var_sym)
    }
    if k == NK_WHILE || k == NK_FOR {
        let v0 = ml_infer_vec_velem_from_pushes(g_n_i0[node], var_sym)
        if v0 != 0 { return v0 }
        return ml_infer_vec_velem_from_pushes(g_n_i1[node], var_sym)
    }
    if k == NK_IF {
        let v0 = ml_infer_vec_velem_from_pushes(g_n_i0[node], var_sym)
        if v0 != 0 { return v0 }
        let v1 = ml_infer_vec_velem_from_pushes(g_n_i1[node], var_sym)
        if v1 != 0 { return v1 }
        return ml_infer_vec_velem_from_pushes(g_n_i2[node], var_sym)
    }
    if k == NK_MATCH {
        var ci: i64 = 0
        while ci < ast_clen(node) {
            let arm = ast_child(node, ci)
            let v = ml_infer_vec_velem_from_pushes(g_n_i2[arm], var_sym)
            if v != 0 { return v }
            ci += 1
        }
    }
    0
}

fn ml_emit_stmt_nll(mut m: MirMod, s: i64, dm: i64, stmt_idx: i64, nll_base: i64, nll_end: i64) {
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
            let msg = if b >= 0 && g_n_kind[b] == NK_LIT_STR { ast_str0(b) } else {
                str.concat("assertion failed at ", ast_format_loc(g_n_start[s]))
            }
            ml_emit_trap(mut m, "assertion_failed", msg)
        }
        ml_switch_bb(ok)
        return
    }
    if k != NK_STMT_VAR && k != NK_STMT_LET { let _ = ml_error(mut m, s, "unknown statement"); return }
    let nsym: i64 = g_n_sym0[s]
    let pat = g_n_i3[s]
    var tk = ml_encode_tuple_type_kinds(a)
    if pat >= 0 && g_n_kind[pat] == NK_PAT_TUPLE {
        if tk == 0 { tk = ml_infer_expr_tkinds(b) }
        let v = ml_emit_expr(mut m, b)
        if g_ml_terminated == 0 { ml_bind_pat(mut m, pat, v, tk) }
        return
    }
    if nsym <= 0 || nsym == SYM_UNDERSCORE { let _ = ml_emit_expr(mut m, b); return }
    let by_ref = g_n_i2[s] != 0 || (a >= 0 && g_n_kind[a] == NK_TY_REF)
    var ve = ml_velem_from_type_in(a, g_ml_cur_mod)
    if ve == 0 && a < 0 {
        if g_chk_ran != 0 {
            if g_chk_f64_vecs.len() > 0 && g_chk_f64_vecs.contains(s) { ve = FT_F64 }
        } else if b >= 0 && g_n_kind[b] == NK_METHOD_CALL {
            let br: i64 = g_n_i0[b]
            let bm: i64 = g_n_sym0[b]
            if (bm == SYM_NEW || bm == SYM_WITH_CAPACITY) && br >= 0 && g_n_kind[br] == NK_PATH && g_n_sym0[br] == SYM_VEC {
                ve = ml_infer_vec_velem_from_pushes(g_ml_cur_fn_body, nsym)
            }
        }
    }
    if !by_ref && (a < 0 || g_n_kind[a] != NK_TY_REFINED) {
        let su = ml_try_stack_unbox(mut m, nsym, b, ve)
        if su >= 0 {
            if g_ml_su_velem >= FT_U8 && g_ml_su_velem <= FT_U64 { g_ml_any_int_flat_vec = 1 }
            ml_loc_push_all_sym(nsym, su, g_ml_su_kind, MT_PTR, 0, 0, 0, g_ml_su_velem, 0)
            let ns = ml_nll_lookup_slot(nsym, nll_base, nll_end)
            let lu = if ns >= 0 { g_nll_lu[ns] } else { -1 }
            let pin = if ns >= 0 { g_nll_pin[ns] } else { 1 }
            ml_drop_push_ex(nsym, g_ml_su_kind, su, 0, lu, pin)
            return
        }
    }
    var kind = ml_infer_expr_kind(b)
    var owned = g_ml_infer_owned
    let is_take_init = b >= 0 && g_n_kind[b] == NK_UNARY && g_n_i0[b] == UOP_TAKE
    let declared = ml_infer_type_node_kind(a)
    if declared != LK_SCALAR { kind = declared }
    if ve == 0 && (kind == LK_FLAT_VEC || kind == LK_VEC) { ve = ml_infer_expr_velem(b) }
    if tk == 0 && (kind == LK_TUPLE || kind == LK_FN) { tk = ml_infer_expr_tkinds(b) }
    var st = ml_resolve_type_struct_in(a, g_ml_cur_mod)
    if st == 0 && (kind == LK_SCALAR || (b >= 0 && g_n_kind[b] == NK_STRUCT_LIT)) {
        st = ml_infer_expr_stype(b)
    }
    if ve != 0 && lk_is_vec(kind) { kind = LK_FLAT_VEC }
    if (k == NK_STMT_VAR || by_ref) && kind == LK_OWNED_STR { kind = LK_STR }
    let is_handle_ref = by_ref && (
        st > 0 || (a >= 0 && ml_ty_is_handle_ptr(a, g_ml_cur_mod)) ||
        (kind != LK_SCALAR && kind != LK_BOOL && kind != LK_FLOAT && !lk_is_simd(kind))
    )
    let use_ref_slot = by_ref && !is_handle_ref
    let stack_plain_struct = !by_ref && !ml_ret_var_has(nsym) && !ml_no_unbox_has(nsym) &&
        g_mod_is_rt[g_ml_cur_mod] == 0 && b >= 0 && g_n_kind[b] == NK_STRUCT_LIT &&
        st > 0 && ml_struct_drop_sym_id(st) == 0 && g_ml_struct_size.get_or(st, 0) > 0 &&
        g_ml_struct_size.get_or(st, 0) <= 256
    var v = -1
    if use_ref_slot {
        v = ml_emit_ref_expr(mut m, b)
    } else if stack_plain_struct {
        v = ml_aggregate_into(mut m, b, st, true)
    } else {
        if stmt_idx >= 0 && nll_end > nll_base {
            v = ml_try_emit_json_parse_owned(mut m, b, dm, stmt_idx, false)
        }
        if v < 0 && g_ml_terminated == 0 {
            v = ml_emit_expr(mut m, b)
        }
        if is_take_init && g_ml_terminated == 0 {
            let t_inn: i64 = g_n_i1[b]
            if t_inn >= 0 && g_n_kind[t_inn] == NK_PATH {
                owned = 1
            }
        } else if !by_ref && st > 0 && g_ml_struct_is_copy.contains(st) && g_ml_terminated == 0 && b >= 0 {
            let bk: i64 = g_n_kind[b]
            if bk == NK_PATH || bk == NK_FIELD_ACCESS {
                let stk = !ml_ret_var_has(nsym) && !ml_no_unbox_has(nsym) && g_mod_is_rt[g_ml_cur_mod] == 0
                v = ml_emit_copy_struct_clone(mut m, v, st, stk)
            }
        }
    }
    if g_ml_terminated != 0 { return }
    var mt = ml_lk_to_mty(kind)
    if by_ref || st > 0 { mt = MT_PTR }
    else if kind == LK_FLOAT {
        if a >= 0 && ml_ftag_from_type_node(a) == FT_F32 { mt = MT_F32 }
        else if a < 0 && v >= 0 && m.vreg_ty[v] == MT_F32 { mt = MT_F32 }
    }
    let sub = ml_lk_to_vsub(kind)
    if ve >= FT_U8 && ve <= FT_U64 { g_ml_any_int_flat_vec = 1 }
    var loc_ft: i64 = FT_I64
    if a >= 0 {
        let dft = ml_ftag_from_type_node(a)
        if ml_ftag_is_int(dft) { loc_ft = dft }
        else if dft == FT_F32 { loc_ft = FT_F32 }
        if !by_ref && kind == LK_SCALAR && ml_ftag_is_narrow(loc_ft) && ml_infer_expr_ftag(b) != loc_ft {
            v = ml_narrow_int_checked(mut m, v, loc_ft)
        }
    } else if !by_ref && kind == LK_SCALAR {
        loc_ft = ml_infer_expr_ftag(b)
        if !ml_ftag_is_int(loc_ft) { loc_ft = FT_I64 }
    } else if mt == MT_F32 {
        loc_ft = FT_F32
    }
    let a_u = ml_unwrap_type_alias(a)
    if a_u >= 0 && g_n_kind[a_u] == NK_TY_REFINED && g_ml_terminated == 0 {
        let cv = ml_ensure_ty(mut m, v, mt)
        ml_emit_refined_check(mut m, a_u, cv, kind, mt, sub, st, tk, ve, loc_ft, if use_ref_slot { 1 } else { 0 })
        if g_ml_terminated != 0 { return }
    }
    let slot = ml_value_slot(mut m, mt, sub)
    ml_store_slot(mut m, slot, mt, sub, v)
    ml_loc_push_all_sym(nsym, slot, kind, mt, sub, st, tk, ve, if use_ref_slot { 1 } else { 0 })
    if loc_ft != FT_I64 {
        g_ml_loc_ftag[g_ml_loc_ftag.len() - 1] = loc_ft
        if ml_ftag_is_int(loc_ft) { g_ml_fn_has_non_i64_loc = 1 }
    }
    if a_u >= 0 && g_n_kind[a_u] == NK_TY_REFINED {
        g_ml_loc_ref_ty[g_ml_loc_ref_ty.len() - 1] = a_u
    }
    if !by_ref && owned != 0 && !ml_ret_var_has(nsym) {
        let drop_fn = ml_struct_drop_sym_id(st)
        let pin_take: i64 = if ml_no_unbox_has(nsym) { 1 } else { 0 }
        if drop_fn > 0 {
            let ns = ml_nll_lookup_slot(nsym, nll_base, nll_end)
            let lu = if ns >= 0 { g_nll_lu[ns] } else { -1 }
            let pin = if pin_take != 0 { 1 } else if ns >= 0 { g_nll_pin[ns] } else { 1 }
            ml_drop_push_ex(nsym, LK_STRUCT_DROP, slot, drop_fn, lu, pin)
        } else if ml_drop_sym_id(kind) > 0 {
            let ns = ml_nll_lookup_slot(nsym, nll_base, nll_end)
            let lu = if ns >= 0 { g_nll_lu[ns] } else { -1 }
            let pin = if pin_take != 0 { 1 } else if ns >= 0 { g_nll_pin[ns] } else { 1 }
            ml_drop_push_ex(nsym, kind, slot, 0, lu, pin)
        }
    }
}

fn ml_emit_stmt(mut m: MirMod, s: i64) {
    ml_emit_stmt_nll(mut m, s, 0, -1, 0, 0)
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
        return ml_emit_rt_call1(mut m, ML_RT_STR_LEN, MT_I64, collection)
    }
    ml_emit_field_load(mut m, collection, 8, FT_I64, LK_SCALAR)
}

fn ml_bind_element(mut m: MirMod, it: i64, collection: i64, ck: i64, v: i64, name_sym: i64) {
    let ve = ml_infer_expr_velem(it)
    var tag = FT_I64
    var kind = LK_SCALAR
    var st: i64 = 0
    var size = 8
    if lk_is_bytes(ck) || lk_is_str(ck) { tag = FT_U8; size = 1 }
    if ck == LK_STRVEC { kind = LK_STR }
    if lk_is_flat_vec(ck) {
        tag = ml_velem_ftag(ve)
        size = ml_velem_size(ve)
        kind = ml_velem_elem_lk(ve)
        if ml_velem_is_struct(ve) { st = ml_velem_struct_sym(ve) }
    }
    let dp = if lk_is_str(ck) { collection } else { ml_load_slot(mut m, collection, MT_PTR, 0) }
    let off = ml_emit_arith_op(mut m, BOP_MUL, v, ml_const_i64(mut m, size))
    let ptr = ml_emit_arith_op(mut m, BOP_ADD, dp, off)
    let val = if st > 0 { ptr } else { ml_emit_field_load(mut m, ptr, 0, tag, kind) }
    let elem = ml_alloc_slot(mut m, 8, 8)
    ml_store_slot(mut m, elem, ml_lk_to_mty(kind), 0, val)
    ml_loc_push_sym(name_sym, elem, kind, st)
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
        if collection < 0 { ml_loc_push_sym(g_n_sym0[e], ctr, LK_SCALAR, 0) }
        else {
            ml_bind_element(mut m, it, collection, ck, v, g_n_sym0[e])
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
    let a = ml_const_sym_str(mut m, MS_TRUE_STR)
    let b = ml_const_sym_str(mut m, MS_FALSE_STR)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_SELECT, MT_PTR, 0, dst, ml_to_bool(mut m, v), a, b, 0)
    dst
}

fn ml_print(mut m: MirMod, e: i64, name: str) -> i64 {
    let arg = if ast_clen(e) > 0 { g_n_i0[ast_child(e, 0)] } else { -1 }
    let lk = if arg >= 0 { ml_infer_expr_kind(arg) } else { LK_STR }
    let release = lk == LK_OWNED_STR && g_ml_infer_owned != 0
    var v = if arg >= 0 { ml_emit_expr(mut m, arg) } else { ml_const_sym_str(mut m, 0) }
    if g_ml_terminated != 0 { return -1 }
    var sym = str.concat("grace_", name)
    if lk_is_str(lk) || lk == LK_BOOL {
        if lk == LK_BOOL { v = ml_bool_str(mut m, v) }
        if str.starts_with(name, "e") { sym = str.concat("grace_io_", name) }
        else { sym = str.concat(sym, "_str") }
    } else if lk == LK_FLOAT {
        v = ml_to_f64_numeric(mut m, v, lk)
        sym = str.concat(sym, "_f64")
    } else if arg >= 0 && lk == LK_SCALAR && ml_infer_expr_ftag(arg) == FT_U64 {
        sym = str.concat(sym, "_u64")
    }
    else { sym = str.concat(sym, "_i64") }
    let _ = ml_emit_rt_call1(mut m, sym_intern_str(sym), MT_VOID, v)
    if release { let _ = ml_emit_rt_call1(mut m, ML_RT_STR_FREE, MT_VOID, v) }
    ml_const_i64(mut m, 0)
}

fn ml_push_args_sym(mut m: MirMod, e: i64, sym: i64, recv: i64) -> i64 {
    let mark = g_ml_arg_stk.len()
    let cl = ast_clen(e)
    let rmask = if sym > 0 { g_ml_fn_ref_mask.get_or(sym, 0) } else { 0 }
    let tmask = if sym > 0 { g_ml_fn_take_mask.get_or(sym, 0) } else { 0 }
    let tsmask = if sym > 0 { g_ml_fn_take_str_mask.get_or(sym, 0) } else { 0 }
    if recv >= 0 { g_ml_arg_stk.push(recv) }
    var i = 0
    while i < cl && g_ml_terminated == 0 {
        let anode = ast_child(e, i)
        let arg = g_n_i0[anode]
        let idx = g_ml_arg_stk.len() - mark
        var av = ml_emit_call_arg_sym(mut m, sym, rmask, idx, arg)
        let is_take = g_n_i1[anode] == PM_TAKE || (idx < 62 && ((tmask >> idx) & 1) != 0)
        if is_take && g_ml_terminated == 0 {
            let inner = if arg >= 0 && g_n_kind[arg] == NK_UNARY && g_n_i0[arg] == UOP_TAKE { g_n_i1[arg] } else { arg }
            let is_take_str = idx < 62 && ((tsmask >> idx) & 1) != 0
            if is_take_str {
                var is_owned_str = false
                if inner >= 0 && g_n_kind[inner] == NK_PATH {
                    let li = ml_loc_find_sym(g_n_sym0[inner])
                    if li >= 0 && g_ml_loc_kind[li] == LK_OWNED_STR {
                        ml_null_local_drop_slot(mut m, g_n_sym0[inner])
                        is_owned_str = true
                    }
                } else if inner >= 0 {
                    if ml_infer_expr_kind(inner) == LK_OWNED_STR && g_ml_infer_owned != 0 {
                        is_owned_str = true
                    }
                }
                if !is_owned_str {
                    av = ml_emit_rt_call1(mut m, ML_RT_STR_DUP, MT_PTR, av)
                }
            } else if inner >= 0 && g_n_kind[inner] == NK_PATH {
                ml_null_local_drop_slot(mut m, g_n_sym0[inner])
            }
        }
        g_ml_arg_stk.push(av)
        i += 1
    }
    mark
}

fn ml_load_call_args(mark: i64, end: i64) {
    g_ml_call_args.clear()
    var i: i64 = mark
    while i < end {
        g_ml_call_args.push(g_ml_arg_stk[i])
        i += 1
    }
}

fn ml_vreg_fast_kind(m: MirMod, v: i64, e: i64) -> i64 {
    if v >= 0 {
        let mt: i64 = m.vreg_ty[v]
        if mt == MT_I64 {
            if e < 0 || g_n_kind[e] != NK_FIELD_ACCESS || sym_first(g_n_sym0[e]) >= 58 {
                return LK_SCALAR
            }
        } else if mt == MT_BOOL {
            return LK_BOOL
        } else if mt == MT_F64 || mt == MT_F32 {
            return LK_FLOAT
        }
    }
    ml_infer_expr_kind(e)
}

// Only call after a consuming operation whose result cannot alias its input.
// A named local is always governed by its lexical drop or by the caller.
pub fn ml_release_text_temp(mut m: MirMod, e: i64, value: i64) {
    if e < 0 || value < 0 || g_ml_terminated != 0 { return }
    let k = g_n_kind[e]
    if k != NK_CALL && k != NK_METHOD_CALL && k != NK_INTERP_STR && k != NK_INDEX && k != NK_BINARY { return }
    if ml_infer_expr_kind(e) != LK_OWNED_STR || g_ml_infer_owned == 0 { return }
    let _ = ml_emit_rt_call1(mut m, ML_RT_STR_FREE, MT_VOID, value)
}

fn ml_release_text_args_stk(mut m: MirMod, e: i64, mark: i64) {
    var i = ast_clen(e)
    while i > 0 {
        i -= 1
        ml_release_text_temp(mut m, g_n_i0[ast_child(e, i)], g_ml_arg_stk[mark + i])
    }
}

fn ml_direct_sym(mut m: MirMod, e: i64, sym: i64, recv: i64, tail: bool) -> i64 {
    let mark = ml_push_args_sym(mut m, e, sym, recv)
    if g_ml_terminated != 0 { g_ml_arg_stk.set_len(mark); return -1 }
    let end = g_ml_arg_stk.len()
    if end - mark != g_ml_fn_param_count.get_or(sym, -1) {
        g_ml_arg_stk.set_len(mark)
        return ml_error(mut m, e, str.concat("argument count mismatch in call to ", sym_str(sym)))
    }
    if !tail {
        let f = g_ml_defined_fns.get_or(sym, -1)
        // Emit the hint at its use, even in dev and when called via an
        // import alias. Only the standard module has intrinsic semantics.
        if recv < 0 && f >= 0 {
            let mks: i64 = g_mod_key_sym[g_n_mod[f]]
            if mks == SYM_MOD_STD_HINT {
                ml_load_call_args(mark, end)
                g_ml_arg_stk.set_len(mark)
                return ml_emit_rt_intrinsic(mut m, str.concat("hint_", ast_str0(f)), g_ml_call_args)
            }
            ml_load_call_args(mark, end)
            let result = ml_emit_direct_fn_call_sym(mut m, sym, g_ml_call_args)
            if mks == SYM_MOD_STD_STR {
                ml_release_text_args_stk(mut m, e, mark)
            }
            g_ml_arg_stk.set_len(mark)
            return result
        }
        ml_load_call_args(mark, end)
        g_ml_arg_stk.set_len(mark)
        return ml_emit_direct_fn_call_sym(mut m, sym, g_ml_call_args)
    }
    let fid = ml_queue_fn_sym(mut m, sym)
    if fid < 0 { g_ml_arg_stk.set_len(mark); return ml_error(mut m, e, "tail call requires a Grace function") }
    let nargs = end - mark
    var i = 0
    while i < nargs {
        g_ml_arg_stk[mark + i] = ml_ensure_ty(mut m, g_ml_arg_stk[mark + i], ml_fn_param_mty_at_sym(sym, i))
        i += 1
    }
    ml_emit_defers_from(mut m, g_ml_defer_base, false)
    ml_emit_drops_from_sym(mut m, g_ml_drop_base, 0)
    ml_emit_arena_pops(mut m, g_ml_arena_depth)
    ml_load_call_args(mark, end)
    g_ml_arg_stk.set_len(mark)
    if ml_is_pair(g_ml_fn_ret_lk) {
        g_ml_call_args.push(m.fn_param_vregs[m.fn_param_vregs_start[g_ml_fid] + m.fn_nparams[g_ml_fid] - 1])
    }
    let _ = mir_emit_call(mut m, g_ml_cur_bb, MOP_TAILCALL, MT_VOID, -1, -1, fid, g_ml_call_args)
    g_ml_terminated = 1
    -1
}

fn ml_call(mut m: MirMod, e: i64, tail: bool) -> i64 {
    let cal = g_n_i0[e]
    if g_n_kind[cal] == NK_PATH {
        let csym: i64 = g_n_sym0[cal]
        if ml_loc_find_sym(csym) < 0 {
            if csym == SYM_SIZEOF || csym == SYM_ALIGNOF {
                return ml_const_i64(mut m, ml_eval_sizeof_or_alignof(g_n_i0[ast_child(e, 0)], csym == SYM_ALIGNOF))
            }
            if csym == SYM_PRINT || csym == SYM_PRINTLN || csym == SYM_EPRINT || csym == SYM_EPRINTLN {
                return ml_print(mut m, e, sym_str(csym))
            }
            let nid = mod_resolve_local_sym(g_ml_cur_mod, csym)
            if nid >= 0 && g_n_kind[nid] == NK_FN {
                let sym = mod_mangle_sym(g_res_mod, g_res_sym)
                if g_ml_defined_fns.contains(sym) { return ml_direct_sym(mut m, e, sym, -1, tail) }
            }
            if g_ml_ext_fn_ret_lk.contains(csym) { return ml_direct_sym(mut m, e, csym, -1, tail) }
            let en_sym = ml_resolve_variant_en_sym(csym, csym)
            if en_sym > 0 { return ml_variant_sym(mut m, en_sym, csym, e) }
            return ml_error(mut m, e, str.concat("unknown function ", sym_str(csym)))
        }
    }
    let ctks = ml_infer_expr_tkinds(cal)
    let fnval = if g_n_kind[cal] == NK_CLOSURE {
        ml_emit_closure_val(mut m, cal, 0, 0, true)
    } else { ml_emit_expr(mut m, cal) }
    let mark = ml_push_args_sym(mut m, e, 0, -1)
    let end = g_ml_arg_stk.len()
    ml_load_call_args(mark, end)
    g_ml_arg_stk.set_len(mark)
    if ctks > 0 {
        let tks_s = sym_str(ctks)
        var ai: i64 = 0
        while ai < g_ml_call_args.len() {
            let pmty = ml_fn_tk_param_mty(tks_s, ai)
            if pmty >= 0 && pmty != MT_I64 {
                if pmty == MT_F64 {
                    let arg_e = g_n_i0[ast_child(e, ai)]
                    let ak = ml_vreg_fast_kind(m, g_ml_call_args[ai], arg_e)
                    g_ml_call_args[ai] = ml_to_f64_numeric(mut m, g_ml_call_args[ai], ak)
                } else if pmty == MT_F32 {
                    let arg_e = g_n_i0[ast_child(e, ai)]
                    let ak = ml_vreg_fast_kind(m, g_ml_call_args[ai], arg_e)
                    let f64v = ml_to_f64_numeric(mut m, g_ml_call_args[ai], ak)
                    g_ml_call_args[ai] = ml_ensure_ty(mut m, f64v, MT_F32)
                } else {
                    g_ml_call_args[ai] = ml_ensure_ty(mut m, g_ml_call_args[ai], pmty)
                }
            }
            ai += 1
        }
        let raw = ml_emit_indirect_call(mut m, fnval, g_ml_call_args)
        let ret_mty = ml_fn_tk_ret_mty(tks_s)
        if ret_mty != MT_I64 && ret_mty != MT_VOID {
            return ml_ensure_ty(mut m, raw, ret_mty)
        }
        return raw
    }
    ml_emit_indirect_call(mut m, fnval, g_ml_call_args)
}

fn ml_variant_sym(mut m: MirMod, en_sym: i64, v_sym: i64, args: i64) -> i64 {
    ml_emit_enum_construct_sym(mut m, en_sym, g_ml_var_tag.get_or(ml_pack2(en_sym, v_sym), 0), args)
}

// Use the public declaration for callback types and numeric coercions. The
// implementation may receive an opaque handle or a raw closure pointer, which
// cannot supply these types on its own.
fn ml_ui_method(mut m: MirMod, e: i64, rk: i64, rv: i64) -> i64 {
    let msym: i64 = g_n_sym0[e]
    if g_link_platform == NATIVE_WEB && rk == LK_UI_APP && msym == SYM_ON_SSR {
        // Do not construct the callback, including its closure or captures.
        return ml_const_i64(mut m, 0)
    }
    let usym = ml_ui_sym_id(rk, msym)
    let decl = if usym > 0 { g_ml_ui_methods.get_or(usym, -1) } else { -1 }
    if decl < 0 { return ml_error(mut m, e, str.concat("unknown UI method ", sym_str(msym))) }
    let np = ast_clen(decl)
    let instance = np > 0 && g_n_i2[ast_child(decl, 0)] != 0
    let first = if rv < 0 { 0 } else { 1 }
    if instance != (rv >= 0) || np != ast_clen(e) + first {
        return ml_error(mut m, e, str.concat("invalid receiver or argument count for UI method ", sym_str(msym)))
    }
    let mark = g_ml_arg_stk.len()
    if rv >= 0 { g_ml_arg_stk.push(rv) }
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
            if g_ml_terminated != 0 { g_ml_arg_stk.set_len(mark); return -1 }
            let expected = ml_infer_type_node_kind(ty)
            if expected == LK_FLOAT {
                value = ml_to_f64_numeric(mut m, value, ml_vreg_fast_kind(m, value, arg))
            } else if expected == LK_SCALAR && ml_vreg_fast_kind(m, value, arg) == LK_FLOAT {
                let fp = ml_ensure_ty(mut m, value, MT_F64)
                value = mir_new_vreg(mut m, MT_I64)
                let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_I64, MT_I64, 0, value, fp, -1, -1, 0)
            }
        }
        g_ml_arg_stk.push(value)
        i += 1
    }
    let end = g_ml_arg_stk.len()
    ml_load_call_args(mark, end)
    g_ml_arg_stk.set_len(mark)
    let result_ty = ml_type_node_to_mty(g_n_i1[decl])
    let result = ml_emit_rt_call_sym(mut m, usym, result_ty, g_ml_call_args)
    if result_ty == MT_VOID { return ml_const_i64(mut m, 0) }
    result
}

fn ml_method(mut m: MirMod, e: i64, tail: bool) -> i64 {
    let r = g_n_i0[e]
    let msym: i64 = g_n_sym0[e]
    let rsym: i64 = g_n_sym0[r]
    if g_ml_has_server_fn != 0 && (msym == SYM_RPC || msym == SYM_RPC_WITH_STATUS) {
        ast_ensure_strs()
        let rpc = mir_rpc_call(mut m, e, msym == SYM_RPC_WITH_STATUS)
        if rpc >= 0 { return rpc }
    }
    if msym == SYM_BYTE_AT && g_proved_bounds.contains(ast_span_key(e)) {
        if ast_clen(e) == 1 && lk_is_str(ml_infer_expr_kind(r)) {
            return ml_emit_proved_byte(mut m, r, g_n_i0[ast_child(e, 0)])
        }
        if ast_clen(e) == 2 && g_n_kind[r] == NK_PATH {
            let mid = mod_resolve_alias_sym(g_ml_cur_mod, rsym)
            if mid >= 0 && g_mod_key_sym[mid] == SYM_MOD_STD_STR {
                return ml_emit_proved_byte(mut m, g_n_i0[ast_child(e, 0)], g_n_i0[ast_child(e, 1)])
            }
        }
    }
    let rkind: i64 = g_n_kind[r]
    if rkind == NK_INDEX && g_n_kind[g_n_i0[r]] == NK_PATH && g_n_sym0[g_n_i0[r]] == SYM_VEC {
        let ve = ml_velem_from_ctor_recv(r)
        let mark = ml_push_args_sym(mut m, e, 0, -1)
        let end = g_ml_arg_stk.len()
        ml_load_call_args(mark, end)
        g_ml_arg_stk.set_len(mark)
        if ve == 0 { return ml_emit_static_stdlib_sym(mut m, SYM_VEC, msym, g_ml_call_args) }
        if msym == SYM_NEW { return ml_emit_rt_call_sym(mut m, ML_RT_BYTES_NEW, MT_PTR, g_ml_call_args) }
        g_ml_call_args.push(ml_const_i64(mut m, ml_velem_size(ve)))
        return ml_emit_rt_call_sym(mut m, sym_intern_str(str.concat("grace_buf_", sym_str(msym))), MT_PTR, g_ml_call_args)
    }
    if rkind == NK_PATH && ml_loc_find_sym(rsym) < 0 {
        if rsym == SYM_TASK && msym == SYM_RACE && ast_clen(e) == 2 {
            // The scheduler joins both fibers synchronously. Their captures can
            // therefore live in the caller's frame until the race returns.
            let c0 = ml_emit_closure_val(mut m, g_n_i0[ast_child(e, 0)], 0, 0, true)
            let c1 = ml_emit_closure_val(mut m, g_n_i0[ast_child(e, 1)], 0, 0, true)
            return ml_emit_rt_call2(mut m, ML_RT_SIM_RACE2, MT_I64, c0, c1)
        }
        if (sym_flags(rsym) & SYMF_STD_INTRINSIC) != 0 {
            if rsym == SYM_MEM { return ml_emit_mem_intrinsic(mut m, sym_str(msym), e) }
            if rsym == SYM_SYS { return ml_emit_sys_intrinsic(mut m, sym_str(msym), e) }
            if rsym == SYM_CPU { return ml_emit_cpu_intrinsic(mut m, sym_str(msym), e) }
            if rsym == SYM_ATOMIC { return ml_emit_atomic_intrinsic(mut m, sym_str(msym), e) }
        }
        let sk = ml_simd_lk_from_sym(rsym)
        if lk_is_simd(sk) {
            if ml_is_pair(sk) { return ml_pair_static(mut m, sk, sym_str(msym), e) }
            return ml_emit_simd_static(mut m, sk, sym_str(msym), e)
        }
        let mid = mod_resolve_alias_sym(g_ml_cur_mod, rsym)
        if mid >= 0 {
            let sym = mod_mangle_sym(mid, msym)
            if g_ml_defined_fns.contains(sym) { return ml_direct_sym(mut m, e, sym, -1, tail) }
        }
        let nid = mod_resolve_local_sym(g_ml_cur_mod, rsym)
        if nid < 0 || g_n_kind[nid] == NK_STRUCT || g_n_kind[nid] == NK_ENUM {
            var typ_sym = rsym
            if nid >= 0 {
                typ_sym = g_res_sym
                let st = mod_mangle_sym(g_res_mod, typ_sym)
                let sym = g_ml_impl_mth.get_or(ml_pack2(st, msym), 0)
                if sym > 0 && g_ml_defined_fns.contains(sym) { return ml_direct_sym(mut m, e, sym, -1, tail) }
                if g_mod_key_sym[g_res_mod] == SYM_MOD_STD_UI {
                    return ml_ui_method(mut m, e, ml_lk_from_sym(typ_sym), -1)
                }
                if g_n_kind[nid] == NK_ENUM {
                    if g_ml_var_tag.contains(ml_pack2(st, msym)) { return ml_variant_sym(mut m, st, msym, e) }
                    let en_sym = ml_resolve_variant_en_sym(msym, sym_concat_dot(rsym, msym))
                    if en_sym > 0 { return ml_variant_sym(mut m, en_sym, msym, e) }
                }
            }
            let mark = ml_push_args_sym(mut m, e, 0, -1)
            let end = g_ml_arg_stk.len()
            ml_load_call_args(mark, end)
            g_ml_arg_stk.set_len(mark)
            let result = ml_emit_static_stdlib_sym(mut m, typ_sym, msym, g_ml_call_args)
            if result >= 0 { return result }
            return ml_error(mut m, e, str.concat("unresolved static method ", str.concat(sym_str(rsym), str.concat(".", sym_str(msym)))))
        }
    }
    if rkind == NK_FIELD_ACCESS && g_n_kind[g_n_i0[r]] == NK_PATH {
        let mid = mod_resolve_alias_sym(g_ml_cur_mod, g_n_sym0[g_n_i0[r]])
        if mid >= 0 {
            let typ = mod_mangle_sym(mid, rsym)
            let sym = g_ml_impl_mth.get_or(ml_pack2(typ, msym), 0)
            if sym > 0 && g_ml_defined_fns.contains(sym) { return ml_direct_sym(mut m, e, sym, -1, tail) }
            if g_ml_var_tag.contains(ml_pack2(typ, msym)) { return ml_variant_sym(mut m, typ, msym, e) }
            let member = mod_resolve_member_sym(mid, rsym)
            if member >= 0 && g_n_kind[member] == NK_STRUCT {
                if g_mod_key_sym[mid] == SYM_MOD_STD_UI {
                    return ml_ui_method(mut m, e, ml_lk_from_sym(rsym), -1)
                }
                let mark = ml_push_args_sym(mut m, e, 0, -1)
                let end = g_ml_arg_stk.len()
                ml_load_call_args(mark, end)
                g_ml_arg_stk.set_len(mark)
                let v = ml_emit_static_stdlib_sym(mut m, rsym, msym, g_ml_call_args)
                if v >= 0 { return v }
            }
        }
    }
    // Single-lookup fast path for local receivers (`v.push(x)`, `m.in_op.push(x)`)
    var st: i64 = 0
    var rk: i64 = LK_SCALAR
    var rv: i64 = -1
    var r_done = false
    if rkind == NK_PATH {
        let li = ml_loc_find_sym(rsym)
        if li >= 0 {
            st = g_ml_loc_stype[li]
            rk = g_ml_loc_kind[li]
            rv = ml_load_slot(mut m, g_ml_loc_slot[li], g_ml_loc_mty[li], g_ml_loc_vsub[li])
            if g_ml_loc_is_ptr[li] != 0 { rv = ml_load_slot(mut m, rv, ml_lk_to_mty(rk), g_ml_loc_vsub[li]) }
            r_done = true
        }
    } else if rkind == NK_FIELD_ACCESS && g_n_kind[g_n_i0[r]] == NK_PATH {
        let bi = ml_loc_find_sym(g_n_sym0[g_n_i0[r]])
        if bi >= 0 {
            let bst: i64 = g_ml_loc_stype[bi]
            if bst > 0 {
                let fkey = ml_pack2(bst, rsym)
                let foff = g_ml_struct_foff.get_or(fkey, -1)
                if foff >= 0 {
                    st = g_ml_struct_fstype.get_or(fkey, 0)
                    rk = g_ml_struct_fkind.get_or(fkey, LK_SCALAR)
                    var bp = ml_load_slot(mut m, g_ml_loc_slot[bi], g_ml_loc_mty[bi], g_ml_loc_vsub[bi])
                    if g_ml_loc_is_ptr[bi] != 0 { bp = ml_load_slot(mut m, bp, MT_PTR, 0) }
                    rv = ml_emit_field_load(mut m, bp, foff, g_ml_struct_ftag.get_or(fkey, FT_I64), rk)
                    r_done = true
                }
            }
        }
    }
    if !r_done {
        rk = ml_infer_expr_kind(r)
        if rk == LK_SCALAR || rkind == NK_STRUCT_LIT { st = ml_infer_expr_stype(r) }
        rv = ml_emit_expr(mut m, r)
    }
    if g_ml_terminated != 0 { return -1 }
    if st > 0 {
        let sym = g_ml_impl_mth.get_or(ml_pack2(st, msym), 0)
        if sym > 0 && g_ml_defined_fns.contains(sym) {
            if (g_ml_fn_take_mask.get_or(sym, 0) & 1) != 0 {
                let r_unw = if rkind == NK_UNARY && g_n_i0[r] == UOP_TAKE { g_n_i1[r] } else { r }
                if r_unw >= 0 && g_n_kind[r_unw] == NK_PATH {
                    ml_null_local_drop_slot(mut m, g_n_sym0[r_unw])
                }
            }
            return ml_direct_sym(mut m, e, sym, rv, tail)
        }
    }
    if (rk >= LK_UI_APP && rk <= LK_UI_ROUTE_CTX) ||
        (rk == LK_UINODE && g_ml_ui_methods.contains(ml_ui_sym_id(rk, msym))) {
        return ml_ui_method(mut m, e, rk, rv)
    }
    if lk_is_flat_vec(rk) || (lk_is_vec(rk) && msym == SYM_SET_LEN) {
        return ml_emit_flat_vec_method(mut m, rv, ml_infer_expr_velem(r), msym, e)
    }
    let saved_hint = g_ml_hint_p0
    let saved_st = g_ml_hint_s1_sym
    if rk == LK_HTTP {
        g_ml_hint_p0 = LK_HTTP_REQ
        if msym == SYM_WS { g_ml_hint_s1_sym = mod_mangle_sym(g_mod_by_key.get_or("std.ws", -1), SYM_WSCONN) }
        if msym == SYM_SSE { g_ml_hint_s1_sym = mod_mangle_sym(g_mod_by_key.get_or("std.sse", -1), SYM_SSEWRITER) }
        let http = g_mod_by_key.get_or("std.http", -1)
        if http >= 0 {
            let sym = mod_mangle_sym(http, sym_concat_und(MS_HTTP_SERVER, msym))
            if g_ml_defined_fns.contains(sym) {
                let value = ml_direct_sym(mut m, e, sym, rv, tail)
                g_ml_hint_p0 = saved_hint
                g_ml_hint_s1_sym = saved_st
                return value
            }
        }
    }
    let mark = ml_push_args_sym(mut m, e, 0, -1)
    g_ml_hint_p0 = saved_hint
    g_ml_hint_s1_sym = saved_st
    if g_ml_terminated != 0 { g_ml_arg_stk.set_len(mark); return -1 }
    let end = g_ml_arg_stk.len()
    let nargs = end - mark
    if lk_is_bytes(rk) {
        let fc = sym_first(msym)
        if fc == 114 || fc == 119 {
            let method = sym_str(msym)
            if (str.starts_with(method, "read_") || str.starts_with(method, "write_")) &&
                (str.ends_with(method, "_le") || str.ends_with(method, "_be")) {
                let width = if str.find(method, "16") >= 0 { 2 } else if str.find(method, "32") >= 0 { 4 } else { 8 }
                let be = str.ends_with(method, "_be")
                let fp = str.find(method, "_f") >= 0
                let proved = g_proved_bounds.contains(ast_span_key(e))
                if proved { g_ml_elided_bounds += 1 }
                if str.starts_with(method, "read_") && nargs == 1 {
                    let a0: i64 = g_ml_arg_stk[mark]
                    g_ml_arg_stk.set_len(mark)
                    return ml_emit_bytes_wide_load(mut m, rv, a0, width, be, str.find(method, "_i") >= 0, fp, proved)
                }
                if str.starts_with(method, "write_") && nargs == 2 {
                    let a0: i64 = g_ml_arg_stk[mark]
                    let a1: i64 = g_ml_arg_stk[mark + 1]
                    g_ml_arg_stk.set_len(mark)
                    return ml_emit_bytes_wide_store(mut m, rv, a0, a1, width, be, fp, proved)
                }
            }
        }
    }
    if lk_is_simd(rk) {
        ml_load_call_args(mark, end)
        g_ml_arg_stk.set_len(mark)
        var kinds = Vec[i64].with_capacity(nargs)
        var i = 0
        while i < nargs { kinds.push(ml_infer_expr_kind(g_n_i0[ast_child(e, i)])); i += 1 }
        if ml_is_pair(rk) { return ml_pair_method(mut m, rk, rv, sym_str(msym), g_ml_call_args, kinds, e) }
        return ml_emit_simd_instance(mut m, rk, rv, sym_str(msym), g_ml_call_args, kinds, e)
    }
    ml_load_call_args(mark, end)
    let v = ml_emit_instance_stdlib_sym(mut m, rk, rv, msym, g_ml_call_args)
    if lk_is_str(rk) || rk == LK_SB || rk == LK_STRVEC || lk_is_bytes(rk) {
        ml_release_text_args_stk(mut m, e, mark)
    }
    g_ml_arg_stk.set_len(mark)
    if lk_is_str(rk) { ml_release_text_temp(mut m, r, rv) }
    if v < 0 { return ml_error(mut m, e, str.concat("unresolved method ", str.concat(sym_str(st), str.concat(".", sym_str(msym))))) }
    v
}

fn ml_emit_symbol_sym(mut m: MirMod, e: i64, sym: i64) -> i64 {
    let gid = ml_static_id_sym(mut m, sym)
    if gid >= 0 { return ml_load_slot(mut m, ml_const_global(mut m, gid), g_ml_static_mty.get_or(sym, MT_I64), 0) }
    let cnode = g_ml_const_str_sym.get_or(sym, -1)
    if cnode >= 0 { return ml_const_ast_str0(mut m, cnode) }
    if g_ml_const_str_idx.contains(sym) {
        return ml_const_str(mut m, g_ml_const_str_pool.get(g_ml_const_str_idx.get_or(sym, 0)))
    }
    if g_ml_const_i64.contains(sym) {
        let v = g_ml_const_i64.get_or(sym, 0)
        let ck = g_ml_const_kind.get_or(sym, CE_INT)
        if ck == CE_FLOAT || ml_infer_expr_kind(e) == LK_FLOAT { return ml_const_f64_bits(mut m, v) }
        if ck == CE_BOOL || ml_infer_expr_kind(e) == LK_BOOL { return ml_const_bool(mut m, v) }
        return ml_const_i64(mut m, v)
    }
    if g_ml_defined_fns.contains(sym) { return ml_emit_fn_ref_closure_sym(mut m, sym) }
    ml_error(mut m, e, str.concat("unresolved symbol ", sym_str(sym)))
}

fn ml_emit_path(mut m: MirMod, e: i64) -> i64 {
    let sym: i64 = g_n_sym0[e]
    let li = ml_loc_find_sym(sym)
    if li >= 0 {
        let v = ml_load_slot(mut m, g_ml_loc_slot[li], g_ml_loc_mty[li], g_ml_loc_vsub[li])
        if g_ml_loc_is_ptr[li] != 0 {
            let lmt = if g_ml_loc_ftag[li] == FT_F32 { MT_F32 } else { ml_lk_to_mty(g_ml_loc_kind[li]) }
            return ml_load_slot(mut m, v, lmt, g_ml_loc_vsub[li])
        }
        return v
    }
    let nid = mod_resolve_local_sym(g_ml_cur_mod, sym)
    if nid >= 0 { return ml_emit_symbol_sym(mut m, e, mod_mangle_sym(g_res_mod, g_res_sym)) }
    let en_sym = ml_resolve_variant_en_sym(sym, sym)
    if en_sym > 0 { return ml_variant_sym(mut m, en_sym, sym, -1) }
    ml_error(mut m, e, str.concat("unresolved variable ", sym_str(sym)))
}

fn ml_read_field(mut m: MirMod, e: i64) -> i64 {
    let b = g_n_i0[e]
    let fsym: i64 = g_n_sym0[e]
    if g_n_kind[b] == NK_PATH {
        let bsym: i64 = g_n_sym0[b]
        if ml_loc_find_sym(bsym) < 0 {
            let mid = mod_resolve_alias_sym(g_ml_cur_mod, bsym)
            if mid >= 0 { return ml_emit_symbol_sym(mut m, e, mod_mangle_sym(mid, fsym)) }
            let nid = mod_resolve_local_sym(g_ml_cur_mod, bsym)
            if nid >= 0 && g_n_kind[nid] == NK_ENUM {
                let en_sym = ml_resolve_variant_en_sym(fsym, sym_concat_dot(bsym, fsym))
                if en_sym > 0 { return ml_variant_sym(mut m, en_sym, fsym, -1) }
            }
        }
    }
    let st = ml_infer_expr_stype(b)
    let ptr = ml_emit_expr(mut m, b)
    if st == 0 {
        if fsym == SYM_NS { return ptr }
        if fsym == SYM_US { return ml_emit_arith_op(mut m, BOP_MUL, ptr, ml_const_i64(mut m, 1000)) }
        if fsym == SYM_MS { return ml_emit_arith_op(mut m, BOP_MUL, ptr, ml_const_i64(mut m, 1000000)) }
        if fsym == SYM_SEC { return ml_emit_arith_op(mut m, BOP_MUL, ptr, ml_const_i64(mut m, 1000000000)) }
    }
    let key = ml_pack2(st, fsym)
    var off = if st > 0 { g_ml_struct_foff.get_or(key, -1) } else { -1 }
    if off < 0 {
        let idx = sym_parse_tuple_idx(fsym)
        if idx >= 0 {
            off = idx * 8
            let btks = ml_infer_expr_tkinds(b)
            let elk = if btks > 0 { ml_tkinds_elem_lk(sym_str(btks), idx, LK_SCALAR) } else { LK_SCALAR }
            let eft = if elk == LK_FLOAT { FT_F64 } else { FT_I64 }
            return ml_emit_field_load(mut m, ptr, off, eft, elk)
        }
        return ml_error(mut m, e, str.concat("unknown field ", str.concat(sym_str(st), str.concat(".", sym_str(fsym)))))
    }
    ml_emit_field_load(mut m, ptr, off, g_ml_struct_ftag.get_or(key, FT_I64), g_ml_struct_fkind.get_or(key, LK_SCALAR))
}

// Pattern bindings are borrowed locals. Alternatives of one pattern write the
// same slots, but a binding must never overwrite a shadowed outer local.
fn ml_pat_bind_sym_ft(mut m: MirMod, sym: i64, v: i64, lk: i64, tk: i64, ft: i64, mark: i64) {
    if mark < 0 || sym <= 0 || sym == SYM_UNDERSCORE { return }
    let prev = ml_loc_find_sym(sym)
    if prev >= mark {
        ml_store_slot(mut m, g_ml_loc_slot[prev], g_ml_loc_mty[prev], g_ml_loc_vsub[prev], v)
        return
    }
    let kind = if lk == LK_OWNED_STR { LK_STR } else { lk }
    let mt = ml_lk_to_mty(kind)
    let sub = ml_lk_to_vsub(kind)
    let slot = ml_value_slot(mut m, mt, sub)
    ml_store_slot(mut m, slot, mt, sub, v)
    ml_loc_push_all_sym(sym, slot, kind, mt, sub, 0, tk, 0, 0)
    if ml_ftag_is_int(ft) && ft != FT_I64 {
        g_ml_loc_ftag[g_ml_loc_ftag.len() - 1] = ft
        g_ml_fn_has_non_i64_loc = 1
    }
}

fn ml_pat_bind_sym(mut m: MirMod, sym: i64, v: i64, lk: i64, tk: i64, mark: i64) {
    ml_pat_bind_sym_ft(mut m, sym, v, lk, tk, FT_I64, mark)
}

// A tuple declaration is irrefutable. Even an identifier which happens to
// name a module constant declares a fresh local here.
fn ml_bind_pat(mut m: MirMod, pat: i64, v: i64, tk: i64) {
    if pat < 0 || g_ml_terminated != 0 { return }
    if g_n_kind[pat] == NK_PAT_IDENT {
        ml_pat_bind_sym(mut m, g_n_sym0[pat], v, LK_SCALAR, tk, g_ml_loc_kind.len())
        return
    }
    if g_n_kind[pat] != NK_PAT_TUPLE { return }
    let tk_s = if tk > 0 { sym_str(tk) } else { "" }
    var i = 0
    while i < ast_clen(pat) {
        let sub = ast_child(pat, i)
        let kind = g_n_kind[sub]
        if kind == NK_PAT_IDENT || kind == NK_PAT_TUPLE {
            let lk = if tk > 0 { ml_tkinds_elem_lk(tk_s, i, LK_SCALAR) } else { LK_SCALAR }
            let sub_tk = if tk > 0 { ml_tkinds_elem_sub(tk_s, i) } else { 0 }
            let eft = if tk > 0 && lk == LK_SCALAR { ml_tkinds_elem_ft(tk_s, i) } else { FT_I64 }
            let ft = if lk == LK_FLOAT { FT_F64 } else { FT_I64 }
            let field = ml_emit_field_load(mut m, v, i * 8, ft, lk)
            if kind == NK_PAT_TUPLE {
                ml_bind_pat(mut m, sub, field, sub_tk)
            } else {
                ml_pat_bind_sym_ft(mut m, g_n_sym0[sub], field, lk, sub_tk, eft, g_ml_loc_kind.len())
            }
        }
        i += 1
    }
}

fn ml_pat_eq(mut m: MirMod, v: i64, lk: i64, rhs: i64, rk: i64, yes: i64, no: i64) {
    if lk_is_str(lk) || lk_is_str(rk) {
        let eq = ml_emit_rt_call2(mut m, ML_RT_STR_EQ, MT_I64, ml_ensure_ty(mut m, v, MT_PTR), ml_ensure_ty(mut m, rhs, MT_PTR))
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
fn ml_pat_variant_sym(mut m: MirMod, en_sym: i64, v_sym: i64, v: i64, yes: i64, no: i64) -> i64 {
    let key = ml_pack2(en_sym, v_sym)
    let tag = g_ml_var_tag.get_or(key, 0)
    let word = ml_ensure_ty(mut m, v, MT_I64)
    if g_ml_enum_niche.get_or(en_sym, 0) != 0 {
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
fn ml_pat_test(mut m: MirMod, pat: i64, v: i64, lk: i64, tk: i64, yes: i64, no: i64, mark: i64) {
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
        let vsym: i64 = g_n_sym0[pat]
        let full_sym: i64 = if pk == NK_PAT_IDENT { vsym } else { g_n_sym1[pat] }
        var sym: i64 = 0
        if pk == NK_PAT_IDENT {
            let id = mod_resolve_local_sym(g_ml_cur_mod, vsym)
            if id >= 0 && g_n_kind[id] == NK_CONST { sym = mod_mangle_sym(g_res_mod, g_res_sym) }
        } else {
            sym = ml_resolve_pat_const_sym(full_sym, vsym)
        }
        if sym > 0 {
            let cnode = g_ml_const_str_sym.get_or(sym, -1)
            if cnode >= 0 {
                let rhs = ml_const_ast_str0(mut m, cnode)
                ml_pat_eq(mut m, v, lk, rhs, LK_STR, yes, no)
                return
            }
            if g_ml_const_str_idx.contains(sym) {
                let rhs = ml_const_str(mut m, g_ml_const_str_pool.get(g_ml_const_str_idx.get_or(sym, 0)))
                ml_pat_eq(mut m, v, lk, rhs, LK_STR, yes, no)
                return
            }
            if g_ml_const_i64.contains(sym) {
                let cv = g_ml_const_i64.get_or(sym, 0)
                let ck = g_ml_const_kind.get_or(sym, CE_INT)
                if ck == CE_FLOAT {
                    ml_pat_eq(mut m, v, lk, ml_const_f64_bits(mut m, cv), LK_FLOAT, yes, no)
                } else {
                    ml_pat_eq(mut m, v, lk, ml_const_i64(mut m, cv), if ck == CE_BOOL { LK_BOOL } else { LK_SCALAR }, yes, no)
                }
                return
            }
        }
        let en_sym = ml_resolve_variant_en_sym(vsym, full_sym)
        if en_sym <= 0 {
            if pk == NK_PAT_IDENT {
                ml_pat_bind_sym(mut m, vsym, v, lk, tk, mark)
                ml_emit_jmp(mut m, yes)
            } else {
                let _ = ml_error(mut m, pat, str.concat("unknown pattern ", sym_str(full_sym)))
                ml_emit_jmp(mut m, no)
            }
            return
        }
        let vkey = ml_pack2(en_sym, vsym)
        if n > g_ml_var_arity.get_or(vkey, 0) {
            let _ = ml_error(mut m, pat, "too many fields in variant pattern")
            ml_emit_jmp(mut m, no)
            return
        }
        let hit = if n == 0 { yes } else { mir_add_bb(mut m, g_ml_fid) }
        off = ml_pat_variant_sym(mut m, en_sym, vsym, v, hit, no)
        if n == 0 { return }
        ml_switch_bb(hit)
        let en = mod_resolve_variant_sym(g_ml_cur_mod, vsym)
        if en >= 0 && mod_mangle_sym(g_n_mod[en], g_n_sym0[en]) == en_sym {
            variant = ast_child(en, g_ml_var_tag.get_or(vkey, 0))
        }
    }
    let tk_s = if tk > 0 { sym_str(tk) } else { "" }
    var i = 0
    while i < n {
        let sub = ast_child(pat, i)
        if g_n_kind[sub] != NK_PAT_WILD {
            var kind = if tk > 0 { ml_tkinds_elem_lk(tk_s, i, LK_SCALAR) } else { LK_SCALAR }
            var nested: i64 = if tk > 0 { ml_tkinds_elem_sub(tk_s, i) } else { 0 }
            if variant >= 0 {
                let ty = g_n_i0[ast_child(variant, i)]
                kind = ml_infer_type_node_kind(ty)
                nested = ml_encode_tuple_type_kinds(ty)
            }
            let ft = if kind == LK_FLOAT { FT_F64 } else { FT_I64 }
            let field = ml_emit_field_load(mut m, v, off + i * 8, ft, kind)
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
        let _ = ml_emit_rt_call1(mut m, ML_RT_STR_FREE, MT_VOID, v)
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
    let nsym: i64 = g_n_sym0[e]
    if nsym > 0 && nsym != SYM_UNDERSCORE {
        let mid = if err_type >= 0 { g_n_mod[err_type] } else { g_ml_cur_mod }
        let kind = ml_infer_type_node_kind(err_type)
        let st = ml_resolve_type_struct_in(err_type, mid)
        ml_loc_push_sym(nsym, err, kind, st)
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
            let rsym: i64 = g_n_sym0[r]
            if rsym == SYM_ARENA {
                let _ = ml_emit_rt_call0(mut m, ML_RT_ARENA_PUSH, MT_VOID)
                g_ml_arena_depth += 1
            } else if rsym == SYM_SIM || (rsym == SYM_TASK && g_n_sym0[h] == SYM_DETERMINISTIC) {
                let seed = if ast_clen(h) > 0 { ml_emit_expr(mut m, g_n_i0[ast_child(h, 0)]) } else { ml_const_i64(mut m, 0) }
                if g_ml_terminated == 0 {
                    let _ = ml_emit_rt_call1(mut m, ML_RT_SIM_ENTER, MT_VOID, seed)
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
        let _ = ml_emit_rt_call0(mut m, ML_RT_SIM_LEAVE, MT_VOID)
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

fn ml_bin_value_ft(mut m: MirMod, e: i64, op: i64, lhs: i64, lk: i64, rhs: i64, rk: i64, ft: i64) -> i64 {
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
    var use_unsigned = ml_ftag_is_unsigned(ft)
    if lk_is_str(lk) && lk_is_str(rk) {
        if op == BOP_ADD { return ml_emit_rt_call2(mut m, ML_RT_STR_CONCAT, MT_PTR, lhs, rhs) }
        if cmp {
            a = ml_emit_rt_call2(mut m, ML_RT_STR_CMP, MT_I64, lhs, rhs)
            b = ml_const_i64(mut m, 0)
            use_unsigned = false
        }
    }
    if !cmp { return ml_emit_compound_op_ft(mut m, op + 1, a, b, ast_span_key(e), ft) }
    var cc = CC_EQ
    if op == BOP_NE { cc = CC_NE }
    else if op == BOP_LT { cc = if use_unsigned { CC_ULT } else { CC_SLT } }
    else if op == BOP_LE { cc = if use_unsigned { CC_ULE } else { CC_SLE } }
    else if op == BOP_GT { cc = if use_unsigned { CC_UGT } else { CC_SGT } }
    else if op == BOP_GE { cc = if use_unsigned { CC_UGE } else { CC_SGE } }
    let v = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, cc, v, a, b, -1, 0)
    v
}

fn ml_bin_value(mut m: MirMod, e: i64, op: i64, lhs: i64, lk: i64, rhs: i64, rk: i64) -> i64 {
    ml_bin_value_ft(mut m, e, op, lhs, lk, rhs, rk, FT_I64)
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
        let bv = ml_emit_expr(mut m, base)
        let iv = ml_emit_expr(mut m, idx)
        let map = bk == LK_HASHMAP || bk == LK_STRMAP
        var get_sym = ML_RT_STR_BYTE_AT
        var set_sym = ML_RT_STRVEC_SET
        if bk == LK_HASHMAP { get_sym = ML_RT_MAP_GET_OR; set_sym = ML_RT_MAP_INSERT }
        if bk == LK_STRMAP { get_sym = ML_RT_STRMAP_GET_OR; set_sym = ML_RT_STRMAP_INSERT }
        if bk == LK_STRVEC { get_sym = ML_RT_STRVEC_GET }
        if bk == LK_DICT { get_sym = ML_RT_DICT_GET; set_sym = ML_RT_DICT_SET }
        let concat = aop == AOP_ADD && (bk == LK_STRVEC || bk == LK_DICT) && lk_is_str(rk)
        var fv = val
        if aop != AOP_ASSIGN {
            let lk = if bk == LK_STRVEC || bk == LK_DICT { LK_STR } else { LK_SCALAR }
            let cur = if map {
                ml_emit_rt_call3(mut m, get_sym, ml_lk_to_mty(lk), bv, iv, ml_const_i64(mut m, 0))
            } else {
                ml_emit_rt_call2(mut m, get_sym, ml_lk_to_mty(lk), bv, iv)
            }
            if aop == 0 { return cur }
            fv = ml_bin_value(mut m, e, aop - 1, cur, lk, val, rk)
            // The text getters return a copy and the setters copy their input.
            if concat { ml_emit_drop_ptr_val_sym(mut m, cur, ML_RT_STR_FREE, 0) }
        }
        let _ = ml_emit_rt_call3(mut m, set_sym, MT_VOID, bv, iv, fv)
        if concat { ml_emit_drop_ptr_val_sym(mut m, fv, ML_RT_STR_FREE, 0) }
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
        let ift = if ml_ftag_is_int(tag) { tag } else { FT_I64 }
        fv = ml_bin_value_ft(mut m, e, aop - 1, cur, lk, val, rk, ift)
    }
    ml_emit_field_store(mut m, addr, 0, tag, fv)
    ml_const_i64(mut m, 0)
}

fn ml_assign(mut m: MirMod, e: i64) -> i64 {
    let op = g_n_i0[e]
    let target = g_n_i1[e]
    let rhs = g_n_i2[e]
    var val = ml_emit_expr(mut m, rhs)
    if g_ml_terminated != 0 { return -1 }
    let rk = ml_vreg_fast_kind(m, val, rhs)
    if g_n_kind[target] == NK_INDEX {
        let result = ml_indexed(mut m, target, op, val, rk)
        if op == AOP_ADD && lk_is_str(rk) && lk_is_str(ml_infer_expr_kind(target)) {
            ml_release_text_temp(mut m, rhs, val)
        }
        return result
    }
    // Single-lookup fast path for simple local assignments (`x = val`, `x += val`)
    if g_n_kind[target] == NK_PATH {
        let li = ml_loc_find_sym(g_n_sym0[target])
        if li >= 0 {
            let lk: i64 = g_ml_loc_kind[li]
            var mt: i64 = g_ml_loc_mty[li]
            let sub: i64 = g_ml_loc_vsub[li]
            let ft: i64 = g_ml_loc_ftag[li]
            let rty: i64 = g_ml_loc_ref_ty[li]
            var ptr: i64 = g_ml_loc_slot[li]
            if g_ml_loc_is_ptr[li] != 0 {
                ptr = ml_load_slot(mut m, ptr, MT_PTR, 0)
                mt = if ft == FT_F32 { MT_F32 } else { ml_lk_to_mty(lk) }
            }
            let ift = if ml_ftag_is_int(ft) { ft } else { FT_I64 }
            if op != AOP_ASSIGN {
                let cur = ml_load_slot(mut m, ptr, mt, sub)
                let input = val
                val = ml_bin_value_ft(mut m, e, op - 1, cur, lk, val, rk, ift)
                if op == AOP_ADD && lk_is_str(lk) && lk_is_str(rk) { ml_release_text_temp(mut m, rhs, input) }
            } else if lk == LK_SCALAR && ml_ftag_is_narrow(ift) && ml_infer_expr_ftag(rhs) != ift {
                val = ml_narrow_int_checked(mut m, val, ift)
            }
            if rty >= 0 && g_ml_terminated == 0 {
                let cv = ml_ensure_ty(mut m, val, mt)
                ml_emit_refined_check(mut m, rty, cv, lk, mt, sub, g_ml_loc_stype[li], g_ml_loc_tkinds[li], g_ml_loc_velem[li], ft, 0)
            }
            ml_store_slot(mut m, ptr, mt, sub, val)
            return ml_const_i64(mut m, 0)
        }
    }
    let lk = ml_infer_expr_kind(target)
    let ptr = ml_emit_place_addr(mut m, target)
    if ptr < 0 { return ml_error(mut m, e, "assignment requires an addressable target") }
    let mt = ml_lk_to_mty(lk)
    let sub = ml_lk_to_vsub(lk)
    var tag = -1
    if g_n_kind[target] == NK_FIELD_ACCESS {
        let st = ml_infer_expr_stype(g_n_i0[target])
        if st > 0 { tag = g_ml_struct_ftag.get_or(ml_pack2(st, g_n_sym0[target]), -1) }
    }
    var aft = if tag >= 0 && ml_ftag_is_int(tag) { tag } else { ml_infer_expr_ftag(target) }
    if op != AOP_ASSIGN {
        let cur = if tag < 0 { ml_load_slot(mut m, ptr, mt, sub) } else { ml_emit_field_load(mut m, ptr, 0, tag, lk) }
        let input = val
        val = ml_bin_value_ft(mut m, e, op - 1, cur, lk, val, rk, aft)
        if op == AOP_ADD && lk_is_str(lk) && lk_is_str(rk) { ml_release_text_temp(mut m, rhs, input) }
    } else if lk == LK_SCALAR && ml_ftag_is_narrow(aft) && ml_infer_expr_ftag(rhs) != aft {
        if tag < 0 || (g_ml_checked_arith != 0 && g_mod_is_rt[g_ml_cur_mod] == 0) {
            val = ml_narrow_int_checked(mut m, val, aft)
        }
    }
    if tag < 0 { ml_store_slot(mut m, ptr, mt, sub, val) }
    else { ml_emit_field_store(mut m, ptr, 0, tag, val) }
    ml_const_i64(mut m, 0)
}

fn ml_aggregate_into(mut m: MirMod, e: i64, st_override: i64, stack_alloc: bool) -> i64 {
    let tuple = g_n_kind[e] == NK_TUPLE
    let st: i64 = if tuple { 0 } else if st_override > 0 { st_override } else { ml_resolve_struct_lit_sym(e) }
    let n = ast_clen(e)
    let size = if st > 0 { g_ml_struct_size.get_or(st, n * 8) } else { n * 8 }
    var ptr = -1
    if stack_alloc {
        ptr = ml_alloc_slot(mut m, if size < 8 { 8 } else { size }, 8)
    } else if st > 0 && ml_struct_drop_sym_id(st) > 0 {
        ptr = ml_emit_rt_call1(mut m, ML_RT_ALLOC, MT_PTR, ml_const_i64(mut m, size))
    } else { ptr = ml_emit_alloc_struct(mut m, size) }
    var i = 0
    while i < n {
        let item = ast_child(e, i)
        let expr = if tuple { item } else { g_n_i0[item] }
        let v = ml_emit_expr(mut m, expr)
        if g_ml_terminated != 0 { return -1 }
        if st > 0 {
            let key = ml_pack2(st, g_n_sym0[item])
            let off = g_ml_struct_foff.get_or(key, i * 8)
            ml_emit_field_store(mut m, ptr, off, g_ml_struct_ftag.get_or(key, FT_I64), v)
        } else {
            let tv = if v >= 0 && m.vreg_ty[v] == MT_F32 { ml_ensure_ty(mut m, v, MT_F64) } else { v }
            ml_emit_field_store(mut m, ptr, i * 8, FT_I64, tv)
        }
        i += 1
    }
    ptr
}

fn ml_aggregate(mut m: MirMod, e: i64) -> i64 {
    ml_aggregate_into(mut m, e, 0, false)
}

fn ml_sequence(mut m: MirMod, e: i64) -> i64 {
    let ek: i64 = g_n_kind[e]
    let interp = ek == NK_INTERP_STR
    let bytes = ek == NK_LIT_BSTR
    let strings = !interp && !bytes && ml_array_lit_is_str(e)
    if bytes {
        let bbuf = Bytes.from_str(ast_str0(e))
        let n = bbuf.len()
        let ptr = ml_emit_rt_call1(mut m, ML_RT_VEC_WITH_CAP, MT_PTR, ml_const_i64(mut m, n))
        var i: i64 = 0
        while i < n {
            let _ = ml_emit_rt_call2(mut m, ML_RT_VEC_PUSH, MT_VOID, ptr, ml_const_i64(mut m, bbuf[i]))
            i += 1
        }
        return ptr
    }
    let n = ast_clen(e)
    let ctor = if interp { ML_RT_SB_WITH_CAP } else if strings { ML_RT_STRVEC_WITH_CAP } else { ML_RT_VEC_WITH_CAP }
    let ptr = ml_emit_rt_call1(mut m, ctor, MT_PTR, ml_const_i64(mut m, n))
    var i = 0
    while i < n {
        let arg = ast_child(e, i)
        let lk = ml_infer_expr_kind(arg)
        var val = ml_emit_expr(mut m, arg)
        var push = if strings { ML_RT_STRVEC_PUSH } else { ML_RT_VEC_PUSH }
        if interp {
            if lk == LK_BOOL { val = ml_bool_str(mut m, val) }
            if lk_is_str(lk) || lk == LK_BOOL { push = ML_RT_SB_PUSH_STR }
            else if lk == LK_FLOAT {
                val = ml_to_f64_numeric(mut m, val, lk)
                push = ML_RT_SB_PUSH_F64
            }
            else if lk == LK_SCALAR && ml_infer_expr_ftag(arg) == FT_U64 {
                push = ML_RT_SB_PUSH_U64
            }
            else { push = ML_RT_SB_PUSH_I64 }
        }
        let _ = ml_emit_rt_call2(mut m, push, MT_VOID, ptr, val)
        if lk_is_str(lk) && (strings || interp) { ml_release_text_temp(mut m, arg, val) }
        i += 1
    }
    if !interp { return ptr }
    let out = ml_emit_rt_call1(mut m, ML_RT_SB_FINISH, MT_PTR, ptr)
    let _ = ml_emit_rt_call1(mut m, ML_RT_SB_FREE, MT_VOID, ptr)
    out
}

pub fn ml_emit_expr(mut m: MirMod, e: i64) -> i64 {
    if g_ml_terminated != 0 { return -1 }
    if e < 0 { return ml_const_i64(mut m, 0) }
    let k = g_n_kind[e]
    let a = g_n_i0[e]
    let b = g_n_i1[e]
    if k == NK_LIT_INT {
        let sf: i64 = g_n_sym1[e]
        if sf > 0 {
            let ft = ml_ftag_from_sym(sf)
            if ml_ftag_is_narrow(ft) { return ml_const_i64(mut m, ml_const_narrow_val(a, ft)) }
        }
        return ml_const_i64(mut m, a)
    }
    if k == NK_LIT_CHAR || k == NK_LIT_BYTE { return ml_const_i64(mut m, a) }
    if k == NK_PATH { return ml_emit_path(mut m, e) }
    if k == NK_METHOD_CALL { return ml_method(mut m, e, false) }
    if k == NK_CALL { return ml_call(mut m, e, false) }
    if k == NK_INDEX { return ml_indexed(mut m, e, 0, -1, LK_SCALAR) }
    if k == NK_LIT_STR || k == NK_LIT_CSTR || k == NK_LIT_TAGSTR { return ml_const_ast_str0(mut m, e) }
    if k == NK_BINARY {
        // Bindings introduced by an is-pattern are visible throughout the
        // true path of &&, including when the result is used as a value.
        if a == BOP_AND { return ml_emit_pattern_expr(mut m, e) }
        let lhs = ml_emit_expr(mut m, b)
        if g_ml_terminated != 0 { return -1 }
        let lk = ml_vreg_fast_kind(m, lhs, b)
        let lft = if lk == LK_FLOAT || lk_is_str(lk) { FT_I64 } else { ml_infer_expr_ftag(b) }
        let right = g_n_i2[e]
        if a == BOP_OR || a == BOP_COALESCE { return ml_short_circuit(mut m, a, lhs, lk, right) }
        let rhs = ml_emit_expr(mut m, right)
        if g_ml_terminated != 0 { return -1 }
        let rk = ml_vreg_fast_kind(m, rhs, right)
        let bft = if lk == LK_FLOAT || rk == LK_FLOAT || lk_is_str(lk) || lk_is_str(rk) {
            FT_I64
        } else if a == BOP_SHL || a == BOP_SHR {
            lft
        } else {
            ml_bin_combine_ftag(a, b, lft, right, ml_infer_expr_ftag(right))
        }
        let result = ml_bin_value_ft(mut m, e, a, lhs, lk, rhs, rk, bft)
        if lk_is_str(lk) && lk_is_str(rk) {
            ml_release_text_temp(mut m, right, rhs)
            ml_release_text_temp(mut m, b, lhs)
        }
        return result
    }
    if k == NK_ASSIGN { return ml_assign(mut m, e) }
    if k == NK_IF { return ml_emit_if(mut m, e, false) }
    if k == NK_BLOCK { return ml_emit_block(mut m, e, false) }
    if k == NK_FIELD_ACCESS { return ml_read_field(mut m, e) }
    if k == NK_RETURN || k == NK_THROW {
        var v = if k == NK_RETURN && g_ml_fn_ret_is_ref_cur != 0 { ml_emit_ref_expr(mut m, a) } else { ml_emit_expr(mut m, a) }
        if k == NK_THROW {
            let f = g_ml_defined_fns.get_or(g_ml_fn_sym, -1)
            let err_type = if f >= 0 && g_n_kind[f] == NK_FN { g_n_i3[f] } else { -1 }
            ml_emit_throw_val(mut m, v, err_type)
            return -1
        }
        if g_ml_fn_ret_is_ref_cur == 0 && !g_ml_fn_ret_borrowed.contains(g_ml_fn_sym) && a >= 0 {
            let rst = g_ml_fn_ret_stype.get_or(g_ml_fn_sym, 0)
            if rst > 0 && g_ml_struct_is_copy.contains(rst) {
                let ak: i64 = g_n_kind[a]
                if ak == NK_PATH || ak == NK_FIELD_ACCESS {
                    v = ml_emit_copy_struct_clone(mut m, v, rst, false)
                }
            }
        }
        let skip = if a >= 0 && g_n_kind[a] == NK_PATH { g_n_sym0[a] } else { 0 }
        ml_emit_defers_from(mut m, g_ml_defer_base, false)
        ml_emit_drops_from_sym(mut m, g_ml_drop_base, skip)
        ml_emit_arena_pops(mut m, g_ml_arena_depth)
        ml_emit_ret_ok(mut m, v)
        return -1
    }
    if k == NK_LIT_BOOL { return ml_const_bool(mut m, a) }
    if k == NK_LIT_FLOAT { return ml_const_f64_bits(mut m, a) }
    if k == NK_WHILE || k == NK_FOR || k == NK_LOOP { return ml_emit_loop(mut m, e) }
    if k == NK_UNARY {
        let v = ml_emit_expr(mut m, b)
        if g_ml_terminated != 0 { return -1 }
        if a == UOP_TAKE {
            if b >= 0 && g_n_kind[b] == NK_PATH { ml_null_local_drop_slot(mut m, g_n_sym0[b]) }
            return v
        }
        if a == UOP_MUT { return v }
        let lk = ml_vreg_fast_kind(m, v, b)
        if a == UOP_BITNOT && lk_is_simd(lk) { return ml_emit_simd_unary_not(mut m, lk, v) }
        if a == UOP_NOT {
            let r = mir_new_vreg(mut m, MT_BOOL)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_ICMP, MT_BOOL, CC_EQ, r, v, ml_const_i64(mut m, 0), -1, 0)
            return r
        }
        if a == UOP_NEG && lk != LK_FLOAT {
            let uft = ml_infer_expr_ftag(b)
            return ml_emit_arith_op_ft(mut m, BOP_SUB, ml_const_i64(mut m, 0), v, uft)
        }
        if a == UOP_NEG {
            let is_f32 = v >= 0 && m.vreg_ty[v] == MT_F32
            let r = mir_new_vreg(mut m, MT_F64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_FNEG, MT_F64, 0, r, ml_ensure_ty(mut m, v, MT_F64), -1, -1, 0)
            if is_f32 {
                let r32 = mir_new_vreg(mut m, MT_F32)
                let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_F32, MT_F32, 0, r32, r, -1, -1, 0)
                return r32
            }
            return r
        }
        let r = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, g_ml_cur_bb, MOP_NOT, MT_I64, 0, r, ml_ensure_ty(mut m, v, MT_I64), -1, -1, 0)
        if a == UOP_BITNOT {
            let uft = ml_infer_expr_ftag(b)
            if ml_ftag_is_narrow(uft) { return ml_narrow_int(mut m, r, uft) }
        }
        return r
    }
    if k == NK_INTERP_STR || k == NK_ARRAY_LIT || k == NK_LIT_BSTR { return ml_sequence(mut m, e) }
    if k == NK_STRUCT_LIT || k == NK_TUPLE { return ml_aggregate(mut m, e) }
    if k == NK_IS || k == NK_MATCH || k == NK_CATCH || k == NK_WITH || k == NK_HANDLE {
        return ml_emit_pattern_expr(mut m, e)
    }
    if k == NK_TRY { return ml_emit_expr(mut m, a) }
    if k == NK_COMPTIME {
        ml_ce_eval_top(a)
        if g_ce_kind == CE_INT { return ml_const_i64(mut m, g_ce_val) }
        if g_ce_kind == CE_BOOL { return ml_const_bool(mut m, g_ce_val) }
        if g_ce_kind == CE_FLOAT { return ml_const_f64_bits(mut m, g_ce_val) }
        if g_ce_kind == CE_STR { return ml_const_str(mut m, g_ml_const_str_pool.get(g_ce_val)) }
        return ml_error(mut m, e, str.concat("cannot evaluate comptime expression: ", g_ce_err_msg))
    }
    if k == NK_CLOSURE { return ml_emit_closure_val(mut m, e, g_ml_hint_p0, g_ml_hint_p1, false) }
    if k == NK_VIEW {
        if a == VIEW_UI { return ml_emit_ui_view(mut m, e) }
        return ml_emit_html_view(mut m, e)
    }
    if k == NK_CAST {
        let v = ml_emit_expr(mut m, a)
        let lk = ml_vreg_fast_kind(m, v, a)
        let dk = ml_infer_type_node_kind(b)
        let cft = ml_ftag_from_type_node(b)
        if dk == LK_FLOAT {
            let fv = if lk != LK_FLOAT && ml_infer_expr_ftag(a) == FT_U64 {
                ml_emit_u64_to_f64(mut m, v)
            } else {
                ml_to_f64_numeric(mut m, v, lk)
            }
            if cft == FT_F32 { return ml_ensure_ty(mut m, fv, MT_F32) }
            return fv
        }
        if lk == LK_FLOAT {
            if cft == FT_U64 { return ml_emit_f64_to_u64(mut m, v) }
            let dst = mir_new_vreg(mut m, MT_I64)
            let _ = mir_emit(mut m, g_ml_cur_bb, MOP_F64_TO_I64, MT_I64, 0, dst, ml_ensure_ty(mut m, v, MT_F64), -1, -1, 0)
            if ml_ftag_is_narrow(cft) { return ml_narrow_int(mut m, dst, cft) }
            return dst
        }
        let res = ml_ensure_ty(mut m, v, ml_lk_to_mty(dk))
        if dk == LK_SCALAR && ml_ftag_is_narrow(cft) { return ml_narrow_int(mut m, res, cft) }
        return res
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
        ml_emit_drops_from_sym(mut m, g_ml_loop_dmark[top], 0)
        ml_emit_jmp(mut m, if k == NK_BREAK { g_ml_loop_exit[top] } else { g_ml_loop_cont[top] })
        return -1
    }
    if k == NK_BECOME {
        let do_tail = g_ml_fn_has_ens == 0
        if g_n_kind[a] == NK_CALL {
            let rv = ml_call(mut m, a, do_tail)
            if !do_tail && g_ml_terminated == 0 {
                ml_emit_defers_from(mut m, g_ml_defer_base, false)
                ml_emit_drops_from_sym(mut m, g_ml_drop_base, 0)
                ml_emit_arena_pops(mut m, g_ml_arena_depth)
                ml_emit_ret_ok(mut m, rv)
            }
            return rv
        }
        if g_n_kind[a] == NK_METHOD_CALL {
            let rv = ml_method(mut m, a, do_tail)
            if !do_tail && g_ml_terminated == 0 {
                ml_emit_defers_from(mut m, g_ml_defer_base, false)
                ml_emit_drops_from_sym(mut m, g_ml_drop_base, 0)
                ml_emit_arena_pops(mut m, g_ml_arena_depth)
                ml_emit_ret_ok(mut m, rv)
            }
            return rv
        }
        return ml_error(mut m, e, "expected call in become")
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
