// compiler/ast.grace — Data-Oriented SoA AST, Diagnostics, and DBM Proof Pools.
//
// Every AST node (item, stmt, expr, type, pattern, view node, param, arm) is a compact
// `i64` index into flat `Vec` / `StrVec` arrays with zero per-node heap allocations.
// Child lists are committed contiguously into `g_ch` after recursive parsing completes.

use std.str
use std.collections.{StrMap, HashSet}

// ---------------------------------------------------------------------------
// Node Kind Tags
// ---------------------------------------------------------------------------

// Module / Top-Level Items (1..29)
pub const NK_MODULE: i64     = 1
pub const NK_USE: i64        = 2    // s0=path ("std.str" or "compiler.lexer")
pub const NK_FN: i64         = 3    // s0=name, s1=owner_type ("" or impl type), i0=flags, i1=ret_ty, i2=body, i3=throws_ty; children=[params..., effects..., requires..., ensures...]
pub const NK_STRUCT: i64     = 4    // s0=name, i0=is_pub; children=[NK_FIELD...]
pub const NK_ENUM: i64       = 5    // s0=name, i0=is_pub; children=[NK_VARIANT...]
pub const NK_VARIANT: i64    = 6    // s0=name, i0=arity; children=[NK_FIELD...]
pub const NK_FIELD: i64      = 7    // s0=name, i0=ty_node, i1=is_pub
pub const NK_TYPE_ALIAS: i64 = 8    // s0=name, i0=ty_node
pub const NK_EFFECT: i64     = 9    // s0=name; children=[NK_FN...]
pub const NK_HANDLER: i64    = 10   // s0=name, s1=effect_name; children=[NK_FN...]
pub const NK_TRAIT: i64      = 11   // s0=name; children=[NK_FN...]
pub const NK_IMPL: i64       = 12   // s0=target_name, s1=trait_name; children=[NK_FN...]
pub const NK_TEST: i64       = 13   // s0=name, i0=body_block
pub const NK_CONST: i64      = 14   // s0=name, i0=ty_node, i1=init_expr, i2=is_pub
pub const NK_STATIC: i64     = 15   // s0=name, i0=ty_node, i1=init_expr, i2=is_mut, i3=is_pub
pub const NK_EXTERN: i64     = 16   // s0=abi; children=[NK_FN...]
pub const NK_PARAM: i64      = 17   // s0=name, i0=mode(0=read,1=mut,2=take), i1=ty_node, i2=is_self

// Use import kinds (stored in NK_USE.i0)
pub const USE_AUTO: i64      = 0    // s0=full_path, s1=alias_or_empty (resolved to module or symbol)
pub const USE_MODULE: i64    = 1    // s0=mod_path, s1=alias
pub const USE_SYMBOL: i64    = 2    // s0=mod_path, s1="sym" or "sym=alias"
pub const USE_GLOB: i64      = 3    // s0=mod_path, s1="*"

// Fn flags (bitmask in NK_FN.i0)
pub const FN_PUB: i64        = 1
pub const FN_MUST: i64       = 2
pub const FN_COMPTIME: i64   = 4
pub const FN_EXTERN: i64     = 8
pub const FN_EXPORT: i64     = 16
pub const FN_EXPR_BODY: i64  = 32
pub const FN_INLINE: i64     = 64
pub const FN_NOINLINE: i64   = 128
pub const FN_COLD: i64       = 256
pub const FN_HOT: i64        = 512
pub const FN_SERVER: i64     = 1024

// Struct flags (bitmask in NK_STRUCT.i0; bit 0 remains is_pub)
pub const STRUCT_PUB: i64    = 1
pub const STRUCT_PACKED: i64 = 2
pub const STRUCT_VALUE: i64  = 4

// Param modes
pub const PM_READ: i64       = 0
pub const PM_MUT: i64        = 1
pub const PM_TAKE: i64       = 2

// Statements (30..49)
pub const NK_STMT_LET: i64      = 30 // s0=name, i0=ty_node, i1=init_expr, i2=is_ref, i3=pat_node
pub const NK_STMT_VAR: i64      = 31 // s0=name, i0=ty_node, i1=init_expr, i2=is_ref, i3=pat_node
pub const NK_STMT_EXPR: i64     = 32 // i0=expr
pub const NK_STMT_DEFER: i64    = 33 // i0=expr, i1=is_errdefer
pub const NK_STMT_CHECK: i64    = 34 // i0=cond_expr, i1=else_expr
pub const NK_STMT_ASSERT: i64   = 35 // i0=cond_expr, i1=msg_expr

// Expressions (50..109)
pub const NK_LIT_INT: i64       = 50 // i0=int_val, s0=raw, s1=suffix
pub const NK_LIT_FLOAT: i64     = 51 // i0=f64_bits, s0=raw, s1=suffix
pub const NK_LIT_BOOL: i64      = 52 // i0=0 or 1
pub const NK_LIT_CHAR: i64      = 53 // i0=codepoint
pub const NK_LIT_BYTE: i64      = 54 // i0=byte_val
pub const NK_LIT_STR: i64       = 55 // s0=decoded_str
pub const NK_LIT_BSTR: i64      = 56 // s0=bytes_str
pub const NK_LIT_CSTR: i64      = 57 // s0=c_str
pub const NK_LIT_TAGSTR: i64    = 58 // s0=body, s1=tag("re"|"sql"), i0=has_interp
pub const NK_INTERP_STR: i64    = 59 // children=[NK_LIT_STR or expr...]
pub const NK_PATH: i64          = 60 // s0=full_path ("a.b" or "x"), s1=last_seg
pub const NK_UNARY: i64         = 61 // i0=op (UOP_*), i1=inner_expr
pub const NK_BINARY: i64        = 62 // i0=op (BOP_*), i1=lhs, i2=rhs
pub const NK_ASSIGN: i64        = 63 // i0=op (AOP_*), i1=target, i2=value
pub const NK_CALL: i64          = 64 // i0=callee; children=[NK_ARG...]
pub const NK_METHOD_CALL: i64   = 65 // i0=receiver, s0=method; children=[NK_ARG...]
pub const NK_ARG: i64           = 66 // i0=value_expr, i1=mode(PM_*), s0=label_or_empty
pub const NK_FIELD_ACCESS: i64  = 67 // i0=base, s0=field_name
pub const NK_INDEX: i64         = 68 // i0=base, i1=index
pub const NK_RANGE: i64         = 69 // i0=start_expr, i1=end_expr, i2=inclusive(0|1)
pub const NK_CAST: i64          = 70 // i0=expr, i1=ty_node
pub const NK_IS: i64            = 71 // i0=expr, i1=pat_node
pub const NK_TRY: i64           = 72 // i0=expr
pub const NK_CATCH: i64         = 73 // i0=expr, i1=handler_expr, s0=bind_name
pub const NK_BLOCK: i64         = 74 // i0=tail_expr (-1 if none); children=[stmts...]
pub const NK_IF: i64            = 75 // i0=cond, i1=then_block, i2=else_expr (-1 if none)
pub const NK_MATCH: i64         = 76 // i0=scrutinee; children=[NK_MATCH_ARM...]
pub const NK_MATCH_ARM: i64     = 77 // i0=pat, i1=guard (-1), i2=body_expr
pub const NK_WHILE: i64         = 78 // i0=cond, i1=body_block
pub const NK_LOOP: i64          = 79 // i0=body_block
pub const NK_FOR: i64           = 80 // s0=var_name, i0=iter_expr, i1=body_block
pub const NK_BREAK: i64         = 81 // i0=val_expr (-1)
pub const NK_CONTINUE: i64      = 82
pub const NK_RETURN: i64        = 83 // i0=val_expr (-1)
pub const NK_THROW: i64         = 84 // i0=val_expr
pub const NK_BECOME: i64        = 85 // i0=call_expr
pub const NK_STRUCT_LIT: i64    = 86 // s0=type_name; children=[NK_ARG(s0=field, i0=val)...]
pub const NK_ARRAY_LIT: i64     = 87 // children=[elem_exprs...]
pub const NK_TUPLE: i64         = 88 // children=[elem_exprs...]
pub const NK_CLOSURE: i64       = 89 // i0=body_expr; children=[NK_PARAM...]
pub const NK_WITH: i64          = 90 // i0=body_block; children=[handler_exprs...]
pub const NK_HANDLE: i64        = 91 // i0=body_block; children=[NK_HANDLER...]
pub const NK_COMPTIME: i64      = 92 // i0=inner_expr
pub const NK_VIEW: i64          = 93 // i0=view_kind(0=html,1=ui); children=[NK_VNODE_*...]

// View DSL Nodes (110..124)
pub const VIEW_HTML: i64        = 0
pub const VIEW_UI: i64          = 1
pub const NK_VNODE_ELEM: i64    = 110 // s0=tag, s1=id, i0=class_expr_or_attr_count, i1=attrs_end_idx; children=[attrs..., child_vnodes...]
// Layout of NK_VNODE_ELEM:
//   s0 = tag name ("div", "a", "section", ...)
//   s1 = static id ("" if none)
//   i0 = number of NK_VATTR children at start of children list (rest are child view nodes)
//   i1 = class_node (-1 if none, else NK_LIT_STR with space-joined classes)
pub const NK_VATTR: i64         = 111 // s0=attr_name, i0=val_expr (-1 for boolean attr)
pub const NK_VNODE_TEXT: i64    = 112 // i0=expr
pub const NK_VNODE_RAW: i64     = 113 // i0=expr
pub const NK_VNODE_COMP: i64    = 114 // i0=expr
pub const NK_VNODE_IF: i64      = 115 // i0=cond, i1=then_count; children=[then_vnodes..., else_vnodes...]
pub const NK_VNODE_FOR: i64     = 116 // s0=var_name, i0=iter_expr; children=[body_vnodes...]
pub const NK_VNODE_STMT: i64    = 117 // i0=stmt_node
pub const NK_VNODE_CODE: i64    = 118 // i0=expr (@code(expr))

// Types (130..145)
pub const NK_TY_PATH: i64       = 130 // s0=full_path, s1=last_name; children=[type_args...]
pub const NK_TY_REF: i64        = 131 // i0=is_mut, i1=inner_ty, s0=prov_str
pub const NK_TY_SLICE: i64      = 132 // i0=elem_ty
pub const NK_TY_ARRAY: i64      = 133 // i0=elem_ty, i1=len_expr
pub const NK_TY_OPT: i64        = 134 // i0=inner_ty
pub const NK_TY_TUPLE: i64      = 135 // children=[elem_tys...]
pub const NK_TY_UNIT: i64       = 136
pub const NK_TY_NEVER: i64      = 137
pub const NK_TY_FN: i64         = 138 // i0=ret_ty; children=[param_tys...]
pub const NK_TY_REFINED: i64    = 139 // s0=bind_name, i0=base_ty, i1=pred_expr

// Patterns (150..165)
pub const NK_PAT_WILD: i64      = 150
pub const NK_PAT_IDENT: i64     = 151 // s0=name, i0=is_mut
pub const NK_PAT_LIT: i64       = 152 // i0=lit_expr
pub const NK_PAT_VARIANT: i64   = 153 // s0=variant_name, s1=full_path; children=[sub_pats...]
pub const NK_PAT_TUPLE: i64     = 154 // children=[sub_pats...]
pub const NK_PAT_RANGE: i64     = 155 // i0=lo_expr, i1=hi_expr, i2=inclusive
pub const NK_PAT_OR: i64        = 156 // children=[sub_pats...]

// Clause / Contract helper nodes (170..175)
pub const NK_CLAUSE_EFF: i64    = 170 // s0=effect_name ("fs.Read", "Log", ...)
pub const NK_CLAUSE_REQ: i64    = 171 // i0=expr
pub const NK_CLAUSE_ENS: i64    = 172 // i0=expr

// Unary operators
pub const UOP_NEG: i64          = 1
pub const UOP_NOT: i64          = 2
pub const UOP_BITNOT: i64       = 3
pub const UOP_TAKE: i64         = 4
pub const UOP_MUT: i64          = 5

// Binary operators
pub const BOP_ADD: i64          = 1
pub const BOP_SUB: i64          = 2
pub const BOP_MUL: i64          = 3
pub const BOP_DIV: i64          = 4
pub const BOP_MOD: i64          = 5
pub const BOP_BITAND: i64       = 6
pub const BOP_BITOR: i64        = 7
pub const BOP_BITXOR: i64       = 8
pub const BOP_SHL: i64          = 9
pub const BOP_SHR: i64          = 10
pub const BOP_EQ: i64           = 11
pub const BOP_NE: i64           = 12
pub const BOP_LT: i64           = 13
pub const BOP_LE: i64           = 14
pub const BOP_GT: i64           = 15
pub const BOP_GE: i64           = 16
pub const BOP_AND: i64          = 17
pub const BOP_OR: i64           = 18
pub const BOP_COALESCE: i64     = 19

// Assign operators
pub const AOP_ASSIGN: i64       = 1
pub const AOP_ADD: i64          = 2
pub const AOP_SUB: i64          = 3
pub const AOP_MUL: i64          = 4
pub const AOP_DIV: i64          = 5
pub const AOP_MOD: i64          = 6
pub const AOP_BITAND: i64       = 7
pub const AOP_BITOR: i64        = 8
pub const AOP_BITXOR: i64       = 9
pub const AOP_SHL: i64          = 10
pub const AOP_SHR: i64          = 11

// ---------------------------------------------------------------------------
// Global SoA AST Pools
// ---------------------------------------------------------------------------
pub static mut g_n_kind: Vec     = 0
pub static mut g_n_start: Vec    = 0
pub static mut g_n_end: Vec      = 0
pub static mut g_n_i0: Vec       = 0
pub static mut g_n_i1: Vec       = 0
pub static mut g_n_i2: Vec       = 0
pub static mut g_n_i3: Vec       = 0
pub static mut g_n_cstart: Vec   = 0
pub static mut g_n_clen: Vec     = 0
pub static mut g_n_s0: StrVec    = 0
pub static mut g_n_s1: StrVec    = 0
pub static mut g_n_mod: Vec      = 0    // owning module ID (0 = entry file, 1.. = imported modules)
pub static mut g_ch: Vec         = 0
pub static mut g_cur_parse_mod: i64 = 0
pub static mut g_ast_inited: i64 = 0

// Real Namespaced Module Registry & Per-Module Symbol Tables (shared by parser, checker, codegen, gmeta)
pub static mut g_mod_count: i64           = 0
pub static mut g_mod_key: StrVec          = 0 // mod_id -> canonical module key ("main", "std.fs", "app.routes")
pub static mut g_mod_prefix: StrVec       = 0 // mod_id -> canonical symbol prefix ("" for main, "gm_std_fs", ...)
pub static mut g_mod_fpath: StrVec        = 0 // mod_id -> source path on disk or "std/<name>.grace"
pub static mut g_mod_src_hash: StrVec     = 0 // mod_id -> SHA-256 of module source text
pub static mut g_mod_abi_hash: StrVec     = 0 // mod_id -> SHA-256 of exported .gmeta interface
pub static mut g_mod_from_gmeta: Vec      = 0 // mod_id -> 1 if loaded from cached .gmeta stub, 0 if parsed from src
pub static mut g_mod_deps_str: StrVec     = 0 // mod_id -> comma-separated direct dependency module keys
pub static mut g_mod_incs_str: StrVec     = 0 // mod_id -> newline-separated "path|sha256" include_str records
pub static mut g_mod_root: Vec            = 0 // mod_id -> NK_MODULE AST node ID
pub static mut g_mod_by_key: StrMap       = 0 // key -> mod_id
pub static mut g_mod_sym_node: StrMap     = 0 // "<mod_id>:<name>" -> top-level AST node ID
pub static mut g_mod_sym_pub: StrMap      = 0 // "<mod_id>:<name>" -> 1 if pub else 0
pub static mut g_mod_alias_target: StrMap = 0 // "<cur_mod>:<alias>" -> target mod_id
pub static mut g_mod_imp_mod: StrMap      = 0 // "<cur_mod>:<local_name>" -> source mod_id
pub static mut g_mod_imp_orig_idx: StrMap = 0 // "<cur_mod>:<local_name>" -> idx into g_mod_imp_orig_str
pub static mut g_mod_imp_orig_str: StrVec = 0
pub static mut g_mod_var_enum: StrMap     = 0 // "<mod_id>:<VarName>" -> enum AST node ID

// Pre-resolved metadata hydrated from cached `.gmeta` stub modules (avoids re-parsing bodies!)
pub static mut g_gmeta_fn_ret_lk: StrMap     = 0 // "<mangled_fn>" -> LocalKind (incl. LK_OWNED_STR!)
pub static mut g_gmeta_fn_tailcc: StrMap     = 0 // "<mangled_fn>" -> 1 if fastcc
pub static mut g_gmeta_fn_throws: StrMap     = 0 // "<mangled_fn>" -> 1 if throws %GraceResult
pub static mut g_gmeta_fn_ret_stype: StrMap  = 0 // "<mangled_fn>" -> mangled struct type name (idx into g_gmeta_str_pool)
pub static mut g_gmeta_fn_ret_tkinds: StrMap = 0 // "<mangled_fn>" -> idx into g_gmeta_str_pool
pub static mut g_gmeta_fn_ret_velem: StrMap  = 0 // "<mangled_fn>" -> Vec[T] elem desc idx into g_gmeta_str_pool
pub static mut g_gmeta_fn_param_lks: StrMap  = 0 // "<mangled_fn>" -> comma-separated param LocalKinds idx
pub static mut g_gmeta_struct_fstype: StrMap = 0 // "<mangled_struct>.<field>" -> idx into g_gmeta_str_pool
pub static mut g_gmeta_struct_flk: StrMap    = 0 // "<mangled_struct>.<field>" -> LocalKind
pub static mut g_gmeta_struct_fvelem: StrMap = 0 // "<mangled_struct>.<field>" -> Vec[T] elem desc idx
pub static mut g_gmeta_struct_foff: StrMap   = 0 // "<mangled_struct>.<field>" -> byte offset
pub static mut g_gmeta_struct_ftag: StrMap   = 0 // "<mangled_struct>.<field>" -> FT_* scalar storage tag
pub static mut g_gmeta_struct_size: StrMap   = 0 // "<mangled_struct>" -> byte size
pub static mut g_gmeta_struct_align: StrMap  = 0 // "<mangled_struct>" -> byte align
pub static mut g_gmeta_static_lk: StrMap     = 0 // "<mangled_static>" -> LocalKind
pub static mut g_gmeta_static_stype: StrMap  = 0 // "<mangled_static>" -> idx into g_gmeta_str_pool
pub static mut g_gmeta_static_velem: StrMap  = 0 // "<mangled_static>" -> idx into g_gmeta_str_pool
pub static mut g_gmeta_fn_ret_ty: StrMap     = 0 // "<mod_id>:<name>" -> checker TY_*
pub static mut g_gmeta_fn_param_tys: StrMap  = 0 // "<mod_id>:<name>" -> idx into g_gmeta_str_pool ("1,4,...")
pub static mut g_gmeta_str_pool: StrVec      = 0 // string pool for gmeta StrMap values

// Last resolution result from `mod_resolve_*`
pub static mut g_res_mod: i64    = -1
pub static mut g_res_name: str   = ""
pub static mut g_res_pub: i64    = 0

// Diagnostics pool
pub static mut g_diag_sev: Vec   = 0 // 0=warning, 1=error
pub static mut g_diag_st: Vec    = 0
pub static mut g_diag_en: Vec    = 0
pub static mut g_diag_code: StrVec = 0
pub static mut g_diag_msg: StrVec  = 0
pub static mut g_diag_help: StrVec = 0
pub static mut g_diag_file: StrVec = 0

// Multi-file source span registry (maps global byte offsets -> exact imported file + text)
pub static mut g_src_base: Vec    = 0
pub static mut g_src_end: Vec     = 0
pub static mut g_src_path: StrVec = 0
pub static mut g_src_text: StrVec = 0
// Lazily indexed source files share a single pool of line-start byte offsets.
static mut g_src_line_base: Vec = 0
static mut g_src_line_count: Vec = 0
static mut g_line_offsets: Vec = 0

// DBM Proof Report pools (span_key = (start << 32) | (end & 0xFFFFFFFF))
pub static mut g_proved_bounds: HashSet = 0
pub static mut g_proved_div0: HashSet   = 0
pub static mut g_proved_preconds: i64   = 0
pub static mut g_proved_refines: i64    = 0

pub fn ast_init() {
    if g_ast_inited == 1 {
        g_n_kind.clear()
        g_n_start.clear()
        g_n_end.clear()
        g_n_i0.clear()
        g_n_i1.clear()
        g_n_i2.clear()
        g_n_i3.clear()
        g_n_cstart.clear()
        g_n_clen.clear()
        g_n_s0.clear()
        g_n_s1.clear()
        g_n_mod.clear()
        g_ch.clear()
        g_cur_parse_mod = 0
        g_mod_count = 0
        g_mod_key.clear()
        g_mod_prefix.clear()
        g_mod_fpath.clear()
        g_mod_src_hash.clear()
        g_mod_abi_hash.clear()
        g_mod_from_gmeta.clear()
        g_mod_deps_str.clear()
        g_mod_incs_str.clear()
        g_mod_root.clear()
        g_mod_by_key.clear()
        g_mod_sym_node.clear()
        g_mod_sym_pub.clear()
        g_mod_alias_target.clear()
        g_mod_imp_mod.clear()
        g_mod_imp_orig_idx.clear()
        g_mod_imp_orig_str.clear()
        g_mod_var_enum.clear()
        g_gmeta_fn_ret_lk.clear()
        g_gmeta_fn_tailcc.clear()
        g_gmeta_fn_throws.clear()
        g_gmeta_fn_ret_stype.clear()
        g_gmeta_fn_ret_tkinds.clear()
        g_gmeta_fn_ret_velem.clear()
        g_gmeta_fn_param_lks.clear()
        g_gmeta_struct_fstype.clear()
        g_gmeta_struct_flk.clear()
        g_gmeta_struct_fvelem.clear()
        g_gmeta_struct_foff.clear()
        g_gmeta_struct_ftag.clear()
        g_gmeta_struct_size.clear()
        g_gmeta_struct_align.clear()
        g_gmeta_static_lk.clear()
        g_gmeta_static_stype.clear()
        g_gmeta_static_velem.clear()
        g_gmeta_fn_ret_ty.clear()
        g_gmeta_fn_param_tys.clear()
        g_gmeta_str_pool.clear()
        g_res_mod = -1
        g_res_name = ""
        g_res_pub = 0
        g_diag_sev.clear()
        g_diag_st.clear()
        g_diag_en.clear()
        g_diag_code.clear()
        g_diag_msg.clear()
        g_diag_help.clear()
        g_diag_file.clear()
        g_src_base.clear()
        g_src_end.clear()
        g_src_path.clear()
        g_src_text.clear()
        g_src_line_base.clear()
        g_src_line_count.clear()
        g_line_offsets.clear()
        g_proved_bounds.clear()
        g_proved_div0.clear()
        g_proved_preconds = 0
        g_proved_refines = 0
        return
    }
    g_n_kind   = Vec.with_capacity(16384)
    g_n_start  = Vec.with_capacity(16384)
    g_n_end    = Vec.with_capacity(16384)
    g_n_i0     = Vec.with_capacity(16384)
    g_n_i1     = Vec.with_capacity(16384)
    g_n_i2     = Vec.with_capacity(16384)
    g_n_i3     = Vec.with_capacity(16384)
    g_n_cstart = Vec.with_capacity(16384)
    g_n_clen   = Vec.with_capacity(16384)
    g_n_s0     = StrVec.with_capacity(16384)
    g_n_s1     = StrVec.with_capacity(16384)
    g_n_mod    = Vec.with_capacity(16384)
    g_ch       = Vec.with_capacity(32768)
    g_cur_parse_mod = 0

    g_mod_count           = 0
    g_mod_key             = StrVec.with_capacity(32)
    g_mod_prefix          = StrVec.with_capacity(32)
    g_mod_fpath           = StrVec.with_capacity(32)
    g_mod_src_hash        = StrVec.with_capacity(32)
    g_mod_abi_hash        = StrVec.with_capacity(32)
    g_mod_from_gmeta      = Vec.with_capacity(32)
    g_mod_deps_str        = StrVec.with_capacity(32)
    g_mod_incs_str        = StrVec.with_capacity(32)
    g_mod_root            = Vec.with_capacity(32)
    g_mod_by_key          = StrMap.with_capacity(32)
    g_mod_sym_node        = StrMap.with_capacity(512)
    g_mod_sym_pub         = StrMap.with_capacity(512)
    g_mod_alias_target    = StrMap.with_capacity(128)
    g_mod_imp_mod         = StrMap.with_capacity(512)
    g_mod_imp_orig_idx    = StrMap.with_capacity(512)
    g_mod_imp_orig_str    = StrVec.with_capacity(512)
    g_mod_var_enum        = StrMap.with_capacity(128)
    g_gmeta_fn_ret_lk     = StrMap.with_capacity(512)
    g_gmeta_fn_tailcc     = StrMap.with_capacity(32)
    g_gmeta_fn_throws     = StrMap.with_capacity(32)
    g_gmeta_fn_ret_stype  = StrMap.with_capacity(128)
    g_gmeta_fn_ret_tkinds = StrMap.with_capacity(64)
    g_gmeta_fn_ret_velem  = StrMap.with_capacity(64)
    g_gmeta_fn_param_lks  = StrMap.with_capacity(128)
    g_gmeta_struct_fstype = StrMap.with_capacity(64)
    g_gmeta_struct_flk    = StrMap.with_capacity(128)
    g_gmeta_struct_fvelem = StrMap.with_capacity(64)
    g_gmeta_struct_foff   = StrMap.with_capacity(128)
    g_gmeta_struct_ftag   = StrMap.with_capacity(128)
    g_gmeta_struct_size   = StrMap.with_capacity(64)
    g_gmeta_struct_align  = StrMap.with_capacity(64)
    g_gmeta_static_lk     = StrMap.with_capacity(128)
    g_gmeta_static_stype  = StrMap.with_capacity(64)
    g_gmeta_static_velem  = StrMap.with_capacity(64)
    g_gmeta_fn_ret_ty     = StrMap.with_capacity(512)
    g_gmeta_fn_param_tys  = StrMap.with_capacity(512)
    g_gmeta_str_pool      = StrVec.with_capacity(256)
    g_res_mod          = -1
    g_res_name         = ""
    g_res_pub          = 0

    g_diag_sev  = Vec.with_capacity(64)
    g_diag_st   = Vec.with_capacity(64)
    g_diag_en   = Vec.with_capacity(64)
    g_diag_code = StrVec.with_capacity(64)
    g_diag_msg  = StrVec.with_capacity(64)
    g_diag_help = StrVec.with_capacity(64)
    g_diag_file = StrVec.with_capacity(64)

    g_src_base  = Vec.with_capacity(32)
    g_src_end   = Vec.with_capacity(32)
    g_src_path  = StrVec.with_capacity(32)
    g_src_text  = StrVec.with_capacity(32)
    g_src_line_base = Vec.with_capacity(32)
    g_src_line_count = Vec.with_capacity(32)
    g_line_offsets = Vec.new()

    g_proved_bounds = HashSet.with_capacity(256)
    g_proved_div0   = HashSet.with_capacity(64)
    g_proved_preconds = 0
    g_proved_refines  = 0
    g_ast_inited = 1
}

pub fn ast_new(kind: i64, start: i64, end_pos: i64, i0: i64, i1: i64, i2: i64, i3: i64, s0: str, s1: str) -> i64 {
    let id = g_n_kind.len()
    g_n_kind.push(kind)
    g_n_start.push(start)
    g_n_end.push(end_pos)
    g_n_i0.push(i0)
    g_n_i1.push(i1)
    g_n_i2.push(i2)
    g_n_i3.push(i3)
    g_n_cstart.push(0)
    g_n_clen.push(0)
    g_n_s0.push(s0)
    g_n_s1.push(s1)
    g_n_mod.push(g_cur_parse_mod)
    id
}

pub fn mod_key_of(mid: i64, name: str) -> str {
    var sb = StringBuilder.with_capacity(str.len(name) + 12)
    sb.push_i64(mid)
    sb.push_byte(58)
    sb.push_str(name)
    sb.finish()
}

pub fn mod_sym_prefix(key: str) -> str {
    if str.eq(key, "main") { return "" }
    let n = str.len(key)
    var sb = StringBuilder.with_capacity(n + 8)
    sb.push_str("gm_")
    var i: i64 = 0
    while i < n {
        let b = str.byte_at(key, i)
        if b == 46 { sb.push_byte(95) }             // '.' -> '_'
        else if b == 95 { sb.push_str("_u") }       // '_' -> '_u' (injective!)
        else if b == 45 { sb.push_str("_d") }       // '-' -> '_d'
        else if b == 47 { sb.push_str("_s") }       // '/' -> '_s'
        else { sb.push_byte(b) }
        i += 1
    }
    sb.finish()
}

pub fn mod_mangle(mid: i64, name: str) -> str {
    if mid <= 0 { return str.concat("", name) }
    let pfx = g_mod_prefix.get(mid)
    if str.len(pfx) == 0 { return str.concat("", name) }
    var sb = StringBuilder.with_capacity(str.len(pfx) + str.len(name) + 2)
    sb.push_str(pfx)
    sb.push_str("__")
    sb.push_str(name)
    sb.finish()
}

pub fn gmeta_pool_put(s: str) -> i64 {
    let idx = g_gmeta_str_pool.len()
    g_gmeta_str_pool.push(s)
    idx
}

pub fn gmeta_pool_get(map: StrMap, key: str) -> str {
    let idx = map.get_or(key, -1)
    if idx < 0 { return "" }
    g_gmeta_str_pool.get(idx)
}

pub fn mod_item_is_pub(id: i64) -> i64 {
    let k: i64 = g_n_kind[id]
    if k == NK_FN {
        if (g_n_i0[id] & FN_PUB) != 0 { return 1 }
        return 0
    }
    if k == NK_STRUCT || k == NK_ENUM || k == NK_EFFECT || k == NK_TRAIT {
        if (g_n_i0[id] & 1) != 0 { return 1 }
        return 0
    }
    if k == NK_TYPE_ALIAS {
        if g_n_i1[id] != 0 { return 1 }
        return 0
    }
    if k == NK_CONST {
        if g_n_i2[id] != 0 { return 1 }
        return 0
    }
    if k == NK_STATIC {
        if g_n_i3[id] != 0 { return 1 }
        return 0
    }
    0
}

pub fn mod_register_module(key: str) -> i64 {
    if g_mod_by_key.contains(key) {
        return g_mod_by_key.get_or(key, 0)
    }
    let id = g_mod_count
    g_mod_count += 1
    g_mod_key.push(key)
    g_mod_prefix.push(mod_sym_prefix(key))
    g_mod_fpath.push("")
    g_mod_src_hash.push("")
    g_mod_abi_hash.push("")
    g_mod_from_gmeta.push(0)
    g_mod_deps_str.push("")
    g_mod_incs_str.push("")
    g_mod_root.push(-1)
    g_mod_by_key.insert(key, id)
    id
}

pub fn mod_register_def(mid: i64, name: str, node_id: i64, is_pub: i64) {
    let k = mod_key_of(mid, name)
    g_mod_sym_node.insert(k, node_id)
    g_mod_sym_pub.insert(k, is_pub)
}

pub fn mod_add_alias(cur_mod: i64, alias: str, target_mod: i64) {
    g_mod_alias_target.insert(mod_key_of(cur_mod, alias), target_mod)
}

pub fn mod_add_sym_import(cur_mod: i64, local_name: str, src_mod: i64, orig_name: str) {
    let k = mod_key_of(cur_mod, local_name)
    // Never overwrite a local definition in cur_mod
    if g_mod_sym_node.contains(k) { return }
    g_mod_imp_mod.insert(k, src_mod)
    let oidx = g_mod_imp_orig_str.len()
    g_mod_imp_orig_str.push(orig_name)
    g_mod_imp_orig_idx.insert(k, oidx)
}

pub fn mod_resolve_alias(cur_mod: i64, alias: str) -> i64 {
    g_mod_alias_target.get_or(mod_key_of(cur_mod, alias), -1)
}

pub fn mod_resolve_member(target_mod: i64, member: str) -> i64 {
    let k = mod_key_of(target_mod, member)
    let nid = g_mod_sym_node.get_or(k, -1)
    if nid >= 0 {
        g_res_mod = target_mod
        g_res_name = g_n_s0.get(nid)
        g_res_pub = g_mod_sym_pub.get_or(k, 0)
    } else {
        g_res_mod = -1
        g_res_name = ""
        g_res_pub = 0
    }
    nid
}

pub fn mod_resolve_local(cur_mod: i64, name: str) -> i64 {
    let k = mod_key_of(cur_mod, name)
    let own = g_mod_sym_node.get_or(k, -1)
    if own >= 0 {
        g_res_mod = cur_mod
        g_res_name = g_n_s0.get(own)
        g_res_pub = 1
        return own
    }
    let smod = g_mod_imp_mod.get_or(k, -1)
    if smod >= 0 {
        let oidx = g_mod_imp_orig_idx.get_or(k, -1)
        var orig: str = name
        if oidx >= 0 { orig = g_mod_imp_orig_str.get(oidx) }
        return mod_resolve_member(smod, orig)
    }
    g_res_mod = -1
    g_res_name = ""
    g_res_pub = 0
    -1
}

pub fn mod_resolve_variant_in_mod(cur_mod: i64, vname: str) -> i64 {
    let k = mod_key_of(cur_mod, vname)
    let en = g_mod_var_enum.get_or(k, -1)
    if en >= 0 { return en }
    // Also check if an enum was imported into cur_mod via symbol/glob import
    let smod = g_mod_imp_mod.get_or(k, -1)
    if smod >= 0 {
        return g_mod_var_enum.get_or(mod_key_of(smod, vname), -1)
    }
    -1
}

pub fn ast_set_children(id: i64, kids: Vec) {
    let n = kids.len()
    if n == 0 {
        g_n_cstart[id] = 0
        g_n_clen[id] = 0
        return
    }
    let st = g_ch.len()
    g_n_cstart[id] = st
    g_n_clen[id] = n
    var i: i64 = 0
    while i < n {
        g_ch.push(kids[i])
        i += 1
    }
}

pub fn ast_child(id: i64, idx: i64) -> i64 {
    g_ch[g_n_cstart[id] + idx]
}

pub fn ast_clen(id: i64) -> i64 {
    g_n_clen[id]
}

pub fn ast_span_key(id: i64) -> i64 {
    (g_n_start[id] << 32) | (g_n_end[id] & 0xFFFFFFFF)
}

pub fn ast_register_source(base: i64, end_pos: i64, path: str, src_text: str) {
    g_src_base.push(base)
    g_src_end.push(end_pos)
    g_src_path.push(path)
    g_src_text.push(src_text)
    g_src_line_base.push(-1)
    g_src_line_count.push(0)
}

// The parser registers disjoint source ranges in increasing offset order.
// End positions are inclusive so an EOF diagnostic belongs to its source.
fn source_for_offset(offset: i64) -> i64 {
    var lo = 0
    var hi = g_src_base.len()
    while lo < hi {
        let mid = lo + (hi - lo) / 2
        if g_src_end[mid] < offset { lo = mid + 1 } else { hi = mid }
    }
    if lo < g_src_base.len() && g_src_base[lo] <= offset { return lo }
    -1
}

// Scan once with length-carrying Bytes. Calling str.byte_at in a loop would
// remeasure the entire NUL-terminated source for every character. The final
// sentinel gives the last line the same exclusive end rule as other lines.
fn index_lines(text: str, mut offsets: Vec) {
    let buf = Bytes.from_str(text)
    var start = 0
    offsets.push(start)
    while start < buf.len() {
        let nl = buf.find_byte(10, start)
        if nl < 0 { break }
        start = nl + 1
        offsets.push(start)
    }
    offsets.push(buf.len() + 1)
}

fn ensure_line_index(si: i64) {
    if g_src_line_base[si] >= 0 { return }
    let base = g_line_offsets.len()
    index_lines(g_src_text.get(si), mut g_line_offsets)
    g_src_line_base[si] = base
    g_src_line_count[si] = g_line_offsets.len() - base - 1
}

// Return a zero-based line number. The newline byte ends the preceding line.
fn line_for_offset(offsets: Vec, base: i64, count: i64, offset: i64) -> i64 {
    var lo = 0
    var hi = count
    while lo + 1 < hi {
        let mid = lo + (hi - lo) / 2
        if offsets[base + mid] <= offset { lo = mid } else { hi = mid }
    }
    lo
}

pub fn ast_format_loc(raw_st: i64) -> str {
    let si = source_for_offset(raw_st)
    if si < 0 { return "" }
    ensure_line_index(si)
    let line = line_for_offset(g_line_offsets, g_src_line_base[si], g_src_line_count[si], raw_st - g_src_base[si])
    str.concat(g_src_path.get(si), str.concat(":", str.from_i64(line + 1)))
}

pub fn diag_clear() {
    g_diag_sev.clear()
    g_diag_st.clear()
    g_diag_en.clear()
    g_diag_code.clear()
    g_diag_msg.clear()
    g_diag_help.clear()
    g_diag_file.clear()
}

pub fn diag_error(code: str, msg: str, start: i64, end_pos: i64, help: str) {
    g_diag_sev.push(1)
    g_diag_st.push(start)
    g_diag_en.push(end_pos)
    g_diag_code.push(code)
    g_diag_msg.push(msg)
    g_diag_help.push(help)
    g_diag_file.push("")
}

pub fn diag_warn(code: str, msg: str, start: i64, end_pos: i64, help: str) {
    g_diag_sev.push(0)
    g_diag_st.push(start)
    g_diag_en.push(end_pos)
    g_diag_code.push(code)
    g_diag_msg.push(msg)
    g_diag_help.push(help)
    g_diag_file.push("")
}

pub fn diag_error_count() -> i64 {
    var n: i64 = 0
    var i: i64 = 0
    let total = g_diag_sev.len()
    while i < total {
        if g_diag_sev[i] == 1 { n += 1 }
        i += 1
    }
    n
}

pub fn diag_render_all(src: str, file_path: str) -> str {
    let total = g_diag_sev.len()
    if total == 0 { return "" }
    var sb = StringBuilder.with_capacity(512)
    var fallback = Vec.new()
    var i: i64 = 0
    while i < total {
        let sev = g_diag_sev[i]
        let raw_st: i64 = g_diag_st[i]
        let raw_en: i64 = g_diag_en[i]
        let code = g_diag_code.get(i)
        let msg = g_diag_msg.get(i)
        let help = g_diag_help.get(i)

        // Resolve exact source file & local byte offsets from multi-file registry
        var use_src: str = src
        var use_path: str = file_path
        var st: i64 = raw_st
        var en: i64 = raw_en
        let si = source_for_offset(raw_st)
        var line = 1
        var line_st = 0
        var line_en = 0
        if si >= 0 {
            use_src = g_src_text.get(si)
            use_path = g_src_path.get(si)
            st -= g_src_base[si]
            en -= g_src_base[si]
            ensure_line_index(si)
            let base = g_src_line_base[si]
            let row = line_for_offset(g_line_offsets, base, g_src_line_count[si], st)
            line = row + 1
            line_st = g_line_offsets[base + row]
            line_en = g_line_offsets[base + row + 1] - 1
        } else {
            if fallback.len() == 0 { index_lines(src, mut fallback) }
            let row = line_for_offset(fallback, 0, fallback.len() - 1, st)
            line = row + 1
            line_st = fallback[row]
            line_en = fallback[row + 1] - 1
        }

        if sev == 1 { sb.push_str("error[") } else { sb.push_str("warning[") }
        sb.push_str(code)
        sb.push_str("]: ")
        sb.push_str(msg)
        sb.push_byte(10)

        var clamped_st = st
        if clamped_st < 0 { clamped_st = 0 }
        if clamped_st > line_en { clamped_st = line_en }
        let col = clamped_st - line_st + 1
        let line_txt = str.slice(use_src, line_st, line_en)

        sb.push_str("  --> ")
        sb.push_str(use_path)
        sb.push_byte(58)
        sb.push_i64(line)
        sb.push_byte(58)
        sb.push_i64(col)
        sb.push_byte(10)
        sb.push_str("   |\n")
        sb.push_i64(line)
        sb.push_str(" | ")
        sb.push_str(line_txt)
        sb.push_byte(10)
        sb.push_str("   | ")
        var sp: i64 = 1
        while sp < col { sb.push_byte(32); sp += 1 }
        var carets: i64 = en - st
        if carets < 1 { carets = 1 }
        if carets > 40 { carets = 40 }
        var cc: i64 = 0
        while cc < carets { sb.push_byte(94); cc += 1 }
        sb.push_byte(10)
        if str.len(help) > 0 {
            sb.push_str("  = help: ")
            sb.push_str(help)
            sb.push_byte(10)
        }
        i += 1
    }
    sb.finish()
}
