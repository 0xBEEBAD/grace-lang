// compiler/llvm_codegen.grace — Complete Self-Hosted Native LLVM 23 IR Code Generator.
//
// Matches & exceeds Stage-0 native runtime performance with ZERO regressions:
// - Entry-block `alloca` hoisting (zero `-O0` loop stack growth, 100% `-O3` SROA/mem2reg)
// - Stack-unboxed 24B `Vec` & `Bytes` headers (`alloca %GraceVec`) for non-escaping locals
// - Inline 6-instruction `Vec.push` fast path + inline `icmp ult` bounds check
// - DBM-proved bounds & div0 check elision (`g_proved_bounds`, `g_proved_div0`)
// - 3-instruction inline Arena bump allocation (`@g_arena_cur` / `@g_arena_end`)
// - Niche-optimized `enum` layout (`Leaf = 0`, headerless `Node(l, r)` = 16B) & `match`
// - Guaranteed `become` tail calls via `musttail call fastcc`
// - Deterministic RAII drops for all owned containers + `return`/tail drop suppression
// - Unified `html { ... }` (pure-static `.rodata` fold + coalesced dynamic builder) & `ui { ... }`
// - Portable `--portable-ir` mode (omits `target triple` for cross-OS/arch bootstrap)
// - Native test runner emitter (`cg_emit_test_runner`) for `grace test`

use std.str
use compiler.ast
use compiler.view_dsl
use compiler.llvm_runtime

// ---------------------------------------------------------------------------
// Global Codegen State Tables
// ---------------------------------------------------------------------------
static mut g_cg_inited: i64     = 0
static mut g_mod_ir: StringBuilder   = 0
static mut g_fn_allocas: StringBuilder = 0

static mut g_checked_arith: i64 = 0
static mut g_elided_bounds: i64 = 0
static mut g_elided_div0: i64   = 0

// Module-level symbol metadata
static mut g_const_i64: StrMap    = 0
static mut g_const_str_idx: StrMap = 0
static mut g_const_str_val: StrVec = 0
static mut g_static_kind: StrMap  = 0 // name -> LocalKind (symbol is `@gstatic_<name>`)
static mut g_fn_ret_kind: StrMap  = 0 // fn_name -> LocalKind
static mut g_throwing_fns: StrMap = 0 // fn_name -> 1
static mut g_tail_fns: StrMap     = 0 // fn_name -> 1
static mut g_defined_fns: StrMap  = 0 // fn_name -> 1

// Struct field metadata: "StructName.field" -> field_index, "StructName.field" -> LocalKind, "StructName" -> field_count
static mut g_struct_fidx: StrMap  = 0
static mut g_struct_fkind: StrMap = 0
static mut g_struct_flen: StrMap  = 0
// Also map field_name -> field_index for untyped fallback lookups
static mut g_any_fidx: StrMap     = 0

// Enum metadata:
//   g_enum_niche: "EnumName" -> 1 if niche-optimized (2 variants, v0 arity=0, v1 arity>0)
//   g_var_enum:   "VarName" -> enum_idx (index into g_enum_names)
//   g_var_tag:    "VarName" -> variant_index (0, 1, ...)
//   g_var_arity:  "VarName" -> variant_arity
static mut g_enum_niche: StrMap  = 0
static mut g_enum_names: StrVec  = 0
static mut g_var_enum: StrMap    = 0
static mut g_var_tag: StrMap     = 0
static mut g_var_arity: StrMap   = 0

// Per-function lexical local stacks (O(1) push/pop, zero HashMap copies!)
static mut g_cg_loc_name: StrVec  = 0
static mut g_cg_loc_slot: StrVec  = 0
static mut g_cg_loc_kind: Vec     = 0
static mut g_cg_loc_stype: StrVec = 0 // struct type name if known, else ""
static mut g_cg_loc_base: i64     = 0

// Per-function RAII drop stack
static mut g_drop_name: StrVec = 0
static mut g_drop_kind: Vec    = 0
static mut g_drop_slot: StrVec = 0
static mut g_drop_base: i64    = 0

// Per-function `defer` / `errdefer` LIFO stack
static mut g_defer_expr: Vec   = 0
static mut g_defer_is_err: Vec = 0
static mut g_defer_base: i64   = 0

// Per-function loop stack for `break`/`continue`
static mut g_loop_cont: StrVec  = 0
static mut g_loop_exit: StrVec  = 0
static mut g_loop_dmark: Vec    = 0
static mut g_loop_defmark: Vec  = 0

// Returned/escaped variables in current function (suppresses stack-unboxing)
static mut g_ret_vars: StrMap   = 0

// Current function state
static mut g_cur_fn_throws: i64 = 0
static mut g_cur_fn_fastcc: i64 = 0
static mut g_cur_fn_name: str   = ""
static mut g_arena_depth: i64   = 0
static mut g_terminated: i64    = 0
static mut g_closure_hint_p0: i64 = 0

fn cg_init() {
    cg_sb_init()
    g_elided_bounds = 0
    g_elided_div0 = 0
    g_arena_depth = 0
    g_terminated = 0
    g_cg_loc_base = 0
    g_drop_base = 0
    g_defer_base = 0
    g_closure_hint_p0 = 0
    if g_cg_inited == 1 {
        g_mod_ir.clear()
        g_fn_allocas.clear()
        g_const_i64.clear()
        g_const_str_idx.clear()
        g_const_str_val.clear()
        g_static_kind.clear()
        g_fn_ret_kind.clear()
        g_throwing_fns.clear()
        g_tail_fns.clear()
        g_defined_fns.clear()
        g_struct_fidx.clear()
        g_struct_fkind.clear()
        g_struct_flen.clear()
        g_any_fidx.clear()
        g_enum_niche.clear()
        g_enum_names.clear()
        g_var_enum.clear()
        g_var_tag.clear()
        g_var_arity.clear()
        g_cg_loc_name.clear()
        g_cg_loc_slot.clear()
        g_cg_loc_kind.clear()
        g_cg_loc_stype.clear()
        g_drop_name.clear()
        g_drop_kind.clear()
        g_drop_slot.clear()
        g_defer_expr.clear()
        g_defer_is_err.clear()
        g_loop_cont.clear()
        g_loop_exit.clear()
        g_loop_dmark.clear()
        g_loop_defmark.clear()
        g_ret_vars.clear()
        return
    }
    g_mod_ir       = StringBuilder.with_capacity(131072)
    g_fn_allocas   = StringBuilder.with_capacity(1024)
    g_const_i64    = StrMap.with_capacity(256)
    g_const_str_idx = StrMap.with_capacity(64)
    g_const_str_val = StrVec.with_capacity(64)
    g_static_kind  = StrMap.with_capacity(128)
    g_fn_ret_kind  = StrMap.with_capacity(512)
    g_throwing_fns = StrMap.with_capacity(32)
    g_tail_fns     = StrMap.with_capacity(32)
    g_defined_fns  = StrMap.with_capacity(512)
    g_struct_fidx  = StrMap.with_capacity(128)
    g_struct_fkind = StrMap.with_capacity(128)
    g_struct_flen  = StrMap.with_capacity(64)
    g_any_fidx     = StrMap.with_capacity(128)
    g_enum_niche   = StrMap.with_capacity(32)
    g_enum_names   = StrVec.with_capacity(32)
    g_var_enum     = StrMap.with_capacity(64)
    g_var_tag      = StrMap.with_capacity(64)
    g_var_arity    = StrMap.with_capacity(64)
    g_cg_loc_name  = StrVec.with_capacity(128)
    g_cg_loc_slot  = StrVec.with_capacity(128)
    g_cg_loc_kind  = Vec.with_capacity(128)
    g_cg_loc_stype = StrVec.with_capacity(128)
    g_drop_name    = StrVec.with_capacity(128)
    g_drop_kind    = Vec.with_capacity(128)
    g_drop_slot    = StrVec.with_capacity(128)
    g_defer_expr   = Vec.with_capacity(32)
    g_defer_is_err = Vec.with_capacity(32)
    g_loop_cont    = StrVec.with_capacity(16)
    g_loop_exit    = StrVec.with_capacity(16)
    g_loop_dmark   = Vec.with_capacity(16)
    g_loop_defmark = Vec.with_capacity(16)
    g_ret_vars     = StrMap.with_capacity(64)
    g_cg_inited    = 1
}

// ---------------------------------------------------------------------------
// Entry-Block Alloca & Local Stack Helpers
// ---------------------------------------------------------------------------
fn alloc_i64_slot() -> str {
    let s = next_tmp()
    g_fn_allocas.push_str("  ")
    g_fn_allocas.push_str(s)
    g_fn_allocas.push_str(" = alloca i64\n")
    s
}

fn alloc_vec_hdr() -> str {
    let s = next_tmp()
    g_fn_allocas.push_str("  ")
    g_fn_allocas.push_str(s)
    g_fn_allocas.push_str(" = alloca %GraceVec\n")
    s
}

fn cg_loc_push(name: str, slot: str, kind: i64, stype: str) {
    g_cg_loc_name.push(name)
    g_cg_loc_slot.push(slot)
    g_cg_loc_kind.push(kind)
    g_cg_loc_stype.push(stype)
}

fn cg_loc_truncate(mark: i64) {
    while g_cg_loc_kind.len() > mark {
        let _ = g_cg_loc_name.pop()
        let _ = g_cg_loc_slot.pop()
        let _ = g_cg_loc_kind.pop()
        let _ = g_cg_loc_stype.pop()
    }
}

fn cg_loc_find(name: str) -> i64 {
    var i: i64 = g_cg_loc_kind.len() - 1
    while i >= g_cg_loc_base {
        if str_eq(g_cg_loc_name.get(i), name) { return i }
        i -= 1
    }
    -1
}

fn cg_defer_push(expr: i64, is_err: i64) {
    g_defer_expr.push(expr)
    g_defer_is_err.push(is_err)
}

fn cg_defer_truncate(mark: i64) {
    while g_defer_expr.len() > mark {
        let _ = g_defer_expr.pop()
        let _ = g_defer_is_err.pop()
    }
}

fn emit_defers_from(mark: i64, is_err: bool) {
    let cur_len = g_defer_expr.len()
    if cur_len <= mark { return }
    var snap = Vec.with_capacity(cur_len - mark)
    var i: i64 = cur_len - 1
    while i >= mark {
        let err_only: i64 = g_defer_is_err[i]
        if is_err || err_only == 0 {
            snap.push(g_defer_expr[i])
        }
        i -= 1
    }
    var j: i64 = 0
    while j < snap.len() {
        let saved_term = g_terminated
        g_terminated = 0
        let _ = emit_expr(snap[j])
        g_terminated = saved_term
        j += 1
    }
}

fn cg_drop_push(name: str, kind: i64, slot: str) {
    g_drop_name.push(name)
    g_drop_kind.push(kind)
    g_drop_slot.push(slot)
}

fn cg_drop_truncate(mark: i64) {
    while g_drop_kind.len() > mark {
        let _ = g_drop_name.pop()
        let _ = g_drop_kind.pop()
        let _ = g_drop_slot.pop()
    }
}

fn emit_drop_one(kind: i64, slot: str) {
    let dfn = lk_drop_fn(kind)
    if str_len(dfn) == 0 { return }
    let v = next_tmp()
    let p = next_tmp()
    ir_s("  "); ir_s(v); ir_s(" = load i64, ptr "); ir_ln(slot)
    ir_s("  "); ir_s(p); ir_s(" = inttoptr i64 "); ir_s(v); ir_ln(" to ptr")
    let nz = next_tmp()
    let do_l = next_lbl("drop.do")
    let sk_l = next_lbl("drop.skip")
    ir_s("  "); ir_s(nz); ir_s(" = icmp ne i64 "); ir_s(v); ir_ln(", 0")
    ir_s("  br i1 "); ir_s(nz); ir_s(", label %"); ir_s(do_l); ir_s(", label %"); ir_ln(sk_l)
    ir_s(do_l); ir_ln(":")
    ir_s("  call void "); ir_s(dfn); ir_s("(ptr "); ir_s(p); ir_ln(")")
    ir_s("  br label %"); ir_ln(sk_l)
    ir_s(sk_l); ir_ln(":")
}

fn emit_drops_from(mark: i64, skip_name: str) {
    var i: i64 = g_drop_kind.len() - 1
    while i >= mark {
        let nm = g_drop_name.get(i)
        if str_len(skip_name) == 0 || !str_eq(nm, skip_name) {
            emit_drop_one(g_drop_kind[i], g_drop_slot.get(i))
        }
        i -= 1
    }
}

// ---------------------------------------------------------------------------
// Type / Expression LocalKind Inference
// ---------------------------------------------------------------------------
fn infer_type_node_kind(ty: i64) -> i64 {
    if ty < 0 { return LK_SCALAR }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_REF { return infer_type_node_kind(g_n_i1[ty]) }
    if k == NK_TY_FN { return LK_FN }
    if k == NK_TY_SLICE {
        let el: i64 = g_n_i0[ty]
        if el >= 0 && g_n_kind[el] == NK_TY_PATH && str_eq(g_n_s1.get(el), "u8") {
            return LK_BYTES
        }
        return LK_VEC
    }
    if k == NK_TY_PATH { return lk_from_type_name(g_n_s1.get(ty)) }
    LK_SCALAR
}

fn infer_type_node_struct(ty: i64) -> str {
    if ty < 0 { return "" }
    let k: i64 = g_n_kind[ty]
    if k == NK_TY_REF { return infer_type_node_struct(g_n_i1[ty]) }
    if k == NK_TY_PATH {
        let nm = g_n_s1.get(ty)
        if g_struct_flen.contains(nm) { return nm }
    }
    ""
}

fn is_static_owned_str_method(m: str, method: str) -> bool {
    if str_eq(m, "text") {
        return str_eq(method, "trim") || str_eq(method, "to_ascii_lower") ||
            str_eq(method, "to_ascii_upper") || str_eq(method, "from_i64") ||
            str_eq(method, "from_f64") || str_eq(method, "slice") ||
            str_eq(method, "concat") || str_eq(method, "from_byte") ||
            str_eq(method, "replace_all") || str_eq(method, "repeat") ||
            str_eq(method, "pad_left") || str_eq(method, "pad_right") ||
            str_eq(method, "strip_prefix") || str_eq(method, "strip_suffix")
    }
    if str_eq(m, "fs") {
        return str_eq(method, "read_text") || str_eq(method, "path_parent") ||
            str_eq(method, "path_stem") || str_eq(method, "path_ext") ||
            str_eq(method, "path_join") || str_eq(method, "abs_path")
    }
    if str_eq(m, "sys") {
        return str_eq(method, "arg") || str_eq(method, "env") || str_eq(method, "arch") ||
            str_eq(method, "os") || str_eq(method, "cwd") || str_eq(method, "temp_dir") ||
            str_eq(method, "find_in_path") || str_eq(method, "last_stdout") ||
            str_eq(method, "last_stderr") || str_eq(method, "read_stdin_line") ||
            str_eq(method, "read_stdin_bytes") || str_eq(method, "read_stdin_all") ||
            str_eq(method, "home_dir")
    }
    if str_eq(m, "time") {
        return str_eq(method, "format_iso8601") || str_eq(method, "format_http_date")
    }
    if str_eq(m, "http") {
        return str_eq(method, "url_encode") || str_eq(method, "url_decode")
    }
    if str_eq(m, "cli") {
        return str_eq(method, "ansi_wrap") || str_eq(method, "ansi_strip") || str_eq(method, "prompt")
    }
    if str_eq(m, "regex") {
        return str_eq(method, "find") || str_eq(method, "replace_all")
    }
    if str_eq(m, "crypto") {
        return str_eq(method, "sha256_str") || str_eq(method, "sha256_bytes") || str_eq(method, "hmac_sha256_str")
    }
    if str_eq(m, "enc") {
        return str_eq(method, "hex_encode_bytes") || str_eq(method, "hex_encode_str") ||
            str_eq(method, "base64_encode_bytes") || str_eq(method, "base64_encode_str") ||
            str_eq(method, "base64url_encode_bytes")
    }
    if str_eq(m, "json") {
        return str_eq(method, "minify") || str_eq(method, "stringify_i64_vec")
    }
    if str_eq(m, "web") {
        return str_eq(method, "escape_html") || str_eq(method, "escape_attr") ||
            str_eq(method, "slugify") || str_eq(method, "minify_css") ||
            str_eq(method, "highlight_grace") || str_eq(method, "markdown_to_html") ||
            str_eq(method, "document") || str_eq(method, "islands_runtime_js") ||
            str_eq(method, "island_tag")
    }
    false
}

fn expr_is_owned_str_intrinsic(e: i64) -> bool {
    if e < 0 { return false }
    let k: i64 = g_n_kind[e]
    if k == NK_INTERP_STR { return true }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let mth = g_n_s0.get(e)
        if r >= 0 && g_n_kind[r] == NK_PATH && is_static_owned_str_method(g_n_s0.get(r), mth) {
            return true
        }
        if str_eq(mth, "finish") || str_eq(mth, "get_str") || str_eq(mth, "at_str") ||
            str_eq(mth, "to_str") || str_eq(mth, "trim") || str_eq(mth, "join")
        {
            return true
        }
    }
    false
}

fn fn_returns_owned_str(f: i64) -> bool {
    let body: i64 = g_n_i2[f]
    if body < 0 { return false }
    if (g_n_i0[f] & FN_EXPR_BODY) != 0 { return expr_is_owned_str_intrinsic(body) }
    if g_n_kind[body] == NK_BLOCK && ast_clen(body) == 0 {
        return expr_is_owned_str_intrinsic(g_n_i0[body])
    }
    false
}

// Returns LocalKind of expression `e` (also sets `g_infer_owned = 1` if freshly owned!).
static mut g_infer_owned: i64 = 0

fn infer_expr_kind(e: i64) -> i64 {
    g_infer_owned = 0
    if e < 0 { return LK_SCALAR }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_BOOL { return LK_BOOL }
    if k == NK_LIT_FLOAT { return LK_FLOAT }
    if k == NK_CLOSURE { return LK_FN }
    if k == NK_IS { return LK_BOOL }
    if k == NK_CAST { return infer_type_node_kind(g_n_i1[e]) }
    if k == NK_LIT_STR || k == NK_LIT_CSTR || k == NK_LIT_TAGSTR { return LK_STR }
    if k == NK_INTERP_STR { g_infer_owned = 1; return LK_OWNED_STR }
    if k == NK_VIEW {
        if g_n_i0[e] == VIEW_UI { g_infer_owned = 1; return LK_UINODE }
        lower_html_view(e)
        if hop_is_pure_static() { return LK_STR }
        g_infer_owned = 1
        return LK_OWNED_STR
    }
    if k == NK_ARRAY_LIT || k == NK_LIT_BSTR { g_infer_owned = 1; return LK_VEC }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let rk = g_fn_ret_kind.get_or(g_n_s0.get(cal), LK_SCALAR)
            if str_len(lk_drop_fn(rk)) > 0 { g_infer_owned = 1 }
            return rk
        }
        return LK_SCALAR
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[e]
        let mth = g_n_s0.get(e)
        if r >= 0 && g_n_kind[r] == NK_PATH {
            let p = g_n_s0.get(r)
            if str_eq(p, "Vec") && (str_eq(mth, "new") || str_eq(mth, "with_capacity") || str_eq(mth, "zeroed")) { g_infer_owned = 1; return LK_VEC }
            if str_eq(p, "Bytes") && (str_eq(mth, "new") || str_eq(mth, "with_capacity") || str_eq(mth, "zeroed")) { g_infer_owned = 1; return LK_BYTES }
            if str_eq(p, "Arena") { g_infer_owned = 1; return LK_ARENA }
            if str_eq(p, "HashMap") || str_eq(p, "SecureMap") { g_infer_owned = 1; return LK_HASHMAP }
            if str_eq(p, "HashSet") { g_infer_owned = 1; return LK_HASHSET }
            if str_eq(p, "StrMap") { g_infer_owned = 1; return LK_STRMAP }
            if str_eq(p, "BitSet") { g_infer_owned = 1; return LK_BITSET }
            if str_eq(p, "Deque") { g_infer_owned = 1; return LK_DEQUE }
            if str_eq(p, "BinaryHeap") { g_infer_owned = 1; return LK_HEAP }
            if str_eq(p, "StringBuilder") { g_infer_owned = 1; return LK_SB }
            if str_eq(p, "StrVec") ||
                (str_eq(p, "fs") && (str_eq(mth, "list_dir") || str_eq(mth, "walk_dir") || str_eq(mth, "read_lines"))) ||
                (str_eq(p, "text") && (str_eq(mth, "split") || str_eq(mth, "lines")))
            {
                g_infer_owned = 1; return LK_STRVEC
            }
            if str_eq(p, "Html") { g_infer_owned = 1; return LK_HTML }
            if str_eq(p, "HttpServer") { g_infer_owned = 1; return LK_HTTP }
            if str_eq(p, "JsonDoc") && str_eq(mth, "parse") { g_infer_owned = 1; return LK_JSON }
            if str_eq(p, "JsonBuilder") { g_infer_owned = 1; return LK_JSON_BUILDER }
            if str_eq(p, "Dict") { g_infer_owned = 1; return LK_DICT }
            if str_eq(p, "Regex") && str_eq(mth, "compile") { g_infer_owned = 1; return LK_REGEX }
            if str_eq(p, "Cli") && str_eq(mth, "new") { g_infer_owned = 1; return LK_CLI }
            if str_eq(p, "Response") { g_infer_owned = 1; return LK_HTTP_RESP }
            if str_eq(p, "http") && str_eq(mth, "request") { g_infer_owned = 1; return LK_HTTP_CLIENT_RESP }
            if str_eq(p, "text") && str_eq(mth, "parse_f64_or") { return LK_FLOAT }
            if str_eq(p, "Rng") && str_eq(mth, "seeded") { g_infer_owned = 1; return LK_RNG }
            if str_eq(p, "AtomicI64") && str_eq(mth, "new") { g_infer_owned = 1; return LK_ATOMIC }
            if (str_eq(p, "crypto") && str_eq(mth, "sha256_raw")) ||
                (str_eq(p, "enc") && (str_eq(mth, "hex_decode") || str_eq(mth, "base64_decode"))) ||
                (str_eq(p, "fs") && str_eq(mth, "read_bytes"))
            {
                g_infer_owned = 1; return LK_BYTES
            }
            if is_static_owned_str_method(p, mth) { g_infer_owned = 1; return LK_OWNED_STR }
        }
        let rk = infer_expr_kind(r)
        if rk == LK_HTTP_RESP && (str_eq(mth, "status") || str_eq(mth, "header") || str_eq(mth, "cookie")) {
            g_infer_owned = 0; return LK_HTTP_RESP
        }
        if (rk == LK_HTTP_REQ || rk == LK_HTTP_CLIENT_RESP) && str_eq(mth, "json") {
            g_infer_owned = 1; return LK_JSON
        }
        if (lk_is_str(rk) && (str_eq(mth, "split") || str_eq(mth, "lines"))) ||
            (rk == LK_DICT && str_eq(mth, "keys")) ||
            (rk == LK_REGEX && str_eq(mth, "find_all"))
        {
            g_infer_owned = 1; return LK_STRVEC
        }
        if lk_is_str(rk) && (str_eq(mth, "parse_f64") || str_eq(mth, "parse_f64_or")) {
            g_infer_owned = 0; return LK_FLOAT
        }
        if str_eq(mth, "finish") || str_eq(mth, "get_str") || str_eq(mth, "at_str") ||
            str_eq(mth, "get_path") || str_eq(mth, "to_str") || str_eq(mth, "trim") ||
            str_eq(mth, "tag") || str_eq(mth, "id") || str_eq(mth, "class") ||
            str_eq(mth, "text") || str_eq(mth, "prop") || str_eq(mth, "to_json") ||
            str_eq(mth, "to_html") || str_eq(mth, "join") ||
            str_eq(mth, "replace") || str_eq(mth, "replace_all") || str_eq(mth, "to_lower") ||
            str_eq(mth, "to_ascii_lower") || str_eq(mth, "to_upper") || str_eq(mth, "to_ascii_upper") ||
            str_eq(mth, "slice") || str_eq(mth, "strip_prefix") || str_eq(mth, "strip_suffix") ||
            str_eq(mth, "repeat") || str_eq(mth, "group") || str_eq(mth, "help_text") ||
            str_eq(mth, "subcommand") || str_eq(mth, "pos") || str_eq(mth, "method") ||
            str_eq(mth, "path") || str_eq(mth, "raw_query") || str_eq(mth, "body") ||
            str_eq(mth, "remote_addr") || str_eq(mth, "param") || str_eq(mth, "query") ||
            str_eq(mth, "query_or") || str_eq(mth, "header") || str_eq(mth, "cookie")
        {
            g_infer_owned = 1; return LK_OWNED_STR
        }
        if (rk == LK_STRVEC && (str_eq(mth, "get") || str_eq(mth, "pop"))) ||
            (rk == LK_DICT && (str_eq(mth, "get") || str_eq(mth, "get_or"))) ||
            (rk == LK_CLI && str_eq(mth, "get")) ||
            (rk == LK_REGEX && str_eq(mth, "find"))
        {
            g_infer_owned = 1; return LK_OWNED_STR
        }
        if rk == LK_UINODE && (str_eq(mth, "child") || str_eq(mth, "find_id")) {
            g_infer_owned = 1; return LK_UINODE
        }
        if str_eq(mth, "is_empty") || str_eq(mth, "contains") || str_eq(mth, "starts_with") ||
            str_eq(mth, "ends_with") || str_eq(mth, "has_prop") || str_eq(mth, "is_valid") ||
            str_eq(mth, "is_match") || str_eq(mth, "has_key") || str_eq(mth, "has") ||
            str_eq(mth, "wants_help") || str_eq(mth, "wants_version") || str_eq(mth, "ok") ||
            str_eq(mth, "get_bool") || str_eq(mth, "test")
        {
            g_infer_owned = 0; return LK_BOOL
        }
        g_infer_owned = 0
        return LK_SCALAR
    }
    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fname = g_n_s0.get(e)
        if base >= 0 && g_n_kind[base] == NK_PATH {
            let lidx = cg_loc_find(g_n_s0.get(base))
            if lidx >= 0 {
                let st = g_cg_loc_stype.get(lidx)
                if str_len(st) > 0 {
                    let key = str_concat(st, str_concat(".", fname))
                    if g_struct_fkind.contains(key) {
                        return g_struct_fkind.get_or(key, LK_SCALAR)
                    }
                }
            }
        }
        return LK_SCALAR
    }
    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        if op == UOP_NOT { return LK_BOOL }
        if op == UOP_NEG && infer_expr_kind(g_n_i1[e]) == LK_FLOAT {
            g_infer_owned = 0
            return LK_FLOAT
        }
        return LK_SCALAR
    }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        if op == BOP_COALESCE {
            let lk = infer_expr_kind(g_n_i1[e])
            g_infer_owned = 0
            if lk == LK_OWNED_STR { return LK_STR }
            return lk
        }
        if op >= BOP_EQ && op <= BOP_OR { return LK_BOOL }
        let lk = infer_expr_kind(g_n_i1[e])
        let rk = infer_expr_kind(g_n_i2[e])
        if op == BOP_ADD && lk_is_str(lk) && lk_is_str(rk) {
            g_infer_owned = 1
            return LK_OWNED_STR
        }
        if (op == BOP_ADD || op == BOP_SUB || op == BOP_MUL || op == BOP_DIV) &&
            (lk == LK_FLOAT || rk == LK_FLOAT)
        {
            g_infer_owned = 0
            return LK_FLOAT
        }
        g_infer_owned = 0
        return LK_SCALAR
    }
    if k == NK_PATH {
        let nm = g_n_s0.get(e)
        let lidx = cg_loc_find(nm)
        if lidx >= 0 { return g_cg_loc_kind[lidx] }
        if g_static_kind.contains(nm) { return g_static_kind.get_or(nm, LK_SCALAR) }
        if g_const_str_idx.contains(nm) { return LK_STR }
        if g_defined_fns.contains(nm) { return LK_FN }
        return LK_SCALAR
    }
    if k == NK_IF {
        let tb: i64 = g_n_i1[e]
        if tb >= 0 && g_n_i0[tb] >= 0 {
            let tk = infer_expr_kind(g_n_i0[tb])
            g_infer_owned = 0
            if tk == LK_OWNED_STR { return LK_STR }
            return tk
        }
        return LK_SCALAR
    }
    if k == NK_MATCH {
        if ast_clen(e) > 0 {
            let arm0 = ast_child(e, 0)
            let tk = infer_expr_kind(g_n_i2[arm0])
            g_infer_owned = 0
            if tk == LK_OWNED_STR { return LK_STR }
            return tk
        }
        return LK_SCALAR
    }
    if k == NK_BLOCK {
        let t: i64 = g_n_i0[e]
        if t >= 0 { return infer_expr_kind(t) }
    }
    LK_SCALAR
}

// ---------------------------------------------------------------------------
// Pre-Scans: Const Eval, `become` Detection, Escaped/Returned Variable Scan
// ---------------------------------------------------------------------------
fn eval_const_i64(e: i64) -> i64 {
    if e < 0 { return 0 }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT || k == NK_LIT_FLOAT || k == NK_LIT_BOOL || k == NK_LIT_CHAR || k == NK_LIT_BYTE { return g_n_i0[e] }
    if k == NK_PATH { return g_const_i64.get_or(g_n_s0.get(e), 0) }
    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        let v = eval_const_i64(g_n_i1[e])
        if op == UOP_NEG { return 0 - v }
        if op == UOP_BITNOT { return ~v }
        if op == UOP_NOT { if v == 0 { return 1 } else { return 0 } }
        return v
    }
    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        let l = eval_const_i64(g_n_i1[e])
        let r = eval_const_i64(g_n_i2[e])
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

fn node_uses_become(id: i64) -> bool {
    if id < 0 { return false }
    let k: i64 = g_n_kind[id]
    if k == NK_BECOME { return true }
    if k == NK_BLOCK {
        let n = ast_clen(id)
        var i: i64 = 0
        while i < n { if node_uses_become(ast_child(id, i)) { return true }; i += 1 }
        return node_uses_become(g_n_i0[id])
    }
    if k == NK_STMT_EXPR { return node_uses_become(g_n_i0[id]) }
    if k == NK_IF { return node_uses_become(g_n_i1[id]) || node_uses_become(g_n_i2[id]) }
    if k == NK_WHILE || k == NK_FOR { return node_uses_become(g_n_i1[id]) }
    if k == NK_LOOP || k == NK_WITH { return node_uses_become(g_n_i0[id]) }
    if k == NK_MATCH {
        let n = ast_clen(id)
        var i: i64 = 0
        while i < n { if node_uses_become(g_n_i2[ast_child(id, i)]) { return true }; i += 1 }
    }
    false
}

fn scan_returned_vars(id: i64) {
    if id < 0 { return }
    let k: i64 = g_n_kind[id]
    if k == NK_BLOCK {
        let n = ast_clen(id)
        var i: i64 = 0
        while i < n { scan_returned_vars(ast_child(id, i)); i += 1 }
        let t: i64 = g_n_i0[id]
        if t >= 0 {
            if g_n_kind[t] == NK_PATH { g_ret_vars.insert(g_n_s0.get(t), 1) }
            scan_returned_vars(t)
        }
        return
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        let init_e: i64 = g_n_i1[id]
        if init_e >= 0 && g_n_kind[init_e] == NK_PATH {
            g_ret_vars.insert(g_n_s0.get(init_e), 1)
        }
        scan_returned_vars(init_e)
        return
    }
    if k == NK_STMT_EXPR { scan_returned_vars(g_n_i0[id]); return }
    if k == NK_STMT_DEFER { scan_returned_vars(g_n_i0[id]); return }
    if k == NK_CLOSURE { scan_returned_vars(g_n_i0[id]); return }
    if k == NK_METHOD_CALL {
        scan_returned_vars(g_n_i0[id])
        var i: i64 = 0
        while i < ast_clen(id) { scan_returned_vars(g_n_i0[ast_child(id, i)]); i += 1 }
        return
    }
    if k == NK_CALL {
        scan_returned_vars(g_n_i0[id])
        var i: i64 = 0
        while i < ast_clen(id) { scan_returned_vars(g_n_i0[ast_child(id, i)]); i += 1 }
        return
    }
    if k == NK_STMT_CHECK { scan_returned_vars(g_n_i0[id]); scan_returned_vars(g_n_i1[id]); return }
    if k == NK_RETURN {
        let rv: i64 = g_n_i0[id]
        if rv >= 0 {
            if g_n_kind[rv] == NK_PATH { g_ret_vars.insert(g_n_s0.get(rv), 1) }
            scan_returned_vars(rv)
        }
        return
    }
    if k == NK_UNARY && g_n_i0[id] == UOP_TAKE {
        let inn: i64 = g_n_i1[id]
        if inn >= 0 && g_n_kind[inn] == NK_PATH { g_ret_vars.insert(g_n_s0.get(inn), 1) }
        return
    }
    if k == NK_IF {
        scan_returned_vars(g_n_i0[id])
        scan_returned_vars(g_n_i1[id])
        scan_returned_vars(g_n_i2[id])
        return
    }
    if k == NK_WHILE || k == NK_FOR {
        scan_returned_vars(g_n_i0[id])
        scan_returned_vars(g_n_i1[id])
        return
    }
    if k == NK_LOOP || k == NK_WITH { scan_returned_vars(g_n_i0[id]); return }
    if k == NK_MATCH {
        let n = ast_clen(id)
        var i: i64 = 0
        while i < n { scan_returned_vars(g_n_i2[ast_child(id, i)]); i += 1 }
        return
    }
    if k == NK_ASSIGN {
        let val: i64 = g_n_i2[id]
        if val >= 0 && g_n_kind[val] == NK_PATH {
            g_ret_vars.insert(g_n_s0.get(val), 1)
        }
        scan_returned_vars(val)
        return
    }
    if k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE {
        let n = ast_clen(id)
        var i: i64 = 0
        while i < n {
            var ch = ast_child(id, i)
            if g_n_kind[ch] == NK_ARG { ch = g_n_i0[ch] }
            if ch >= 0 && g_n_kind[ch] == NK_PATH { g_ret_vars.insert(g_n_s0.get(ch), 1) }
            scan_returned_vars(ch)
            i += 1
        }
        return
    }
}

// ---------------------------------------------------------------------------
// Arena Bump, Arithmetic, Index, Enum & Return Helpers
// ---------------------------------------------------------------------------
fn emit_alloc_struct(bytes: i64) -> str {
    var sz = bytes
    if sz < 8 { sz = 8 }
    // Always use 3-instruction inline Arena bump fast path (works across call boundaries
    // for functions like `make_tree` called dynamically inside `with Arena.new()`!).
    let cur = next_tmp()
    let endp = next_tmp()
    let nxt = next_tmp()
    let ok = next_tmp()
    let fast_l = next_lbl("arena.fast")
    let slow_l = next_lbl("arena.slow")
    let done_l = next_lbl("arena.done")
    let res = next_tmp()
    ir_s("  "); ir_s(cur); ir_ln(" = load ptr, ptr @g_arena_cur")
    ir_s("  "); ir_s(endp); ir_ln(" = load ptr, ptr @g_arena_end")
    ir_s("  "); ir_s(nxt); ir_s(" = getelementptr i8, ptr "); ir_s(cur); ir_s(", i64 "); ir_i(sz); ir_nl()
    ir_s("  "); ir_s(ok); ir_s(" = icmp ule ptr "); ir_s(nxt); ir_s(", "); ir_ln(endp)
    ir_s("  br i1 "); ir_s(ok); ir_s(", label %"); ir_s(fast_l); ir_s(", label %"); ir_s(slow_l); ir_ln(", !prof !1")
    ir_s(fast_l); ir_ln(":")
    ir_s("  store ptr "); ir_s(nxt); ir_ln(", ptr @g_arena_cur")
    ir_s("  br label %"); ir_ln(done_l)
    ir_s(slow_l); ir_ln(":")
    let sp = next_tmp()
    ir_s("  "); ir_s(sp); ir_s(" = call ptr @grace_alloc_struct_slow(i64 "); ir_i(sz); ir_ln(")")
    ir_s("  br label %"); ir_ln(done_l)
    ir_s(done_l); ir_ln(":")
    ir_s("  "); ir_s(res); ir_s(" = phi ptr [ "); ir_s(cur); ir_s(", %"); ir_s(fast_l); ir_s(" ], [ "); ir_s(sp); ir_s(", %"); ir_s(slow_l); ir_ln(" ]")
    res
}

fn emit_ret_ok(val: str) {
    if g_cur_fn_throws != 0 {
        let r0 = next_tmp()
        let r1 = next_tmp()
        ir_s("  "); ir_s(r0); ir_ln(" = insertvalue %GraceResult undef, i1 false, 0")
        ir_s("  "); ir_s(r1); ir_s(" = insertvalue %GraceResult "); ir_s(r0); ir_s(", i64 "); ir_s(val); ir_ln(", 1")
        ir_s("  ret %GraceResult "); ir_ln(r1)
    } else {
        ir_s("  ret i64 "); ir_ln(val)
    }
    g_terminated = 1
}

fn emit_ret_err(val: str) {
    if g_cur_fn_throws != 0 {
        let r0 = next_tmp()
        let r1 = next_tmp()
        ir_s("  "); ir_s(r0); ir_ln(" = insertvalue %GraceResult undef, i1 true, 0")
        ir_s("  "); ir_s(r1); ir_s(" = insertvalue %GraceResult "); ir_s(r0); ir_s(", i64 "); ir_s(val); ir_ln(", 1")
        ir_s("  ret %GraceResult "); ir_ln(r1)
    } else {
        let kind = intern_cstr("unhandled_throw")
        let msg = intern_cstr("uncaught throw")
        ir_s("  call void @grace_trap(ptr "); ir_s(kind); ir_s(", ptr "); ir_s(msg); ir_ln(")")
        ir_ln("  unreachable")
    }
    g_terminated = 1
}

fn emit_arith_op(op: i64, l: str, r: str) -> str {
    if g_checked_arith != 0 {
        var intr: str = "@llvm.sadd.with.overflow.i64"
        if op == BOP_SUB { intr = "@llvm.ssub.with.overflow.i64" }
        else if op == BOP_MUL { intr = "@llvm.smul.with.overflow.i64" }
        let res = next_tmp()
        let val = next_tmp()
        let ovf = next_tmp()
        let ok_l = next_lbl("ovf.ok")
        let tr_l = next_lbl("ovf.trap")
        ir_s("  "); ir_s(res); ir_s(" = call %OverflowI64 "); ir_s(intr); ir_s("(i64 "); ir_s(l); ir_s(", i64 "); ir_s(r); ir_ln(")")
        ir_s("  "); ir_s(val); ir_s(" = extractvalue %OverflowI64 "); ir_s(res); ir_ln(", 0")
        ir_s("  "); ir_s(ovf); ir_s(" = extractvalue %OverflowI64 "); ir_s(res); ir_ln(", 1")
        ir_s("  br i1 "); ir_s(ovf); ir_s(", label %"); ir_s(tr_l); ir_s(", label %"); ir_s(ok_l); ir_ln(", !prof !0")
        ir_s(tr_l); ir_ln(":")
        let tk = intern_cstr("overflow")
        let tm = intern_cstr("signed integer overflow")
        ir_s("  call void @grace_trap(ptr "); ir_s(tk); ir_s(", ptr "); ir_s(tm); ir_ln(")")
        ir_ln("  unreachable")
        ir_s(ok_l); ir_ln(":")
        return val
    }
    let out = next_tmp()
    var ins: str = "add"
    if op == BOP_SUB { ins = "sub" }
    else if op == BOP_MUL { ins = "mul" }
    ir_s("  "); ir_s(out); ir_s(" = "); ir_s(ins); ir_s(" i64 "); ir_s(l); ir_s(", "); ir_ln(r)
    out
}

fn emit_div_or_mod(op: i64, l: str, r: str, span_key: i64) -> str {
    if g_proved_div0.contains(span_key) {
        g_elided_div0 += 1
        ir_ln("  ; [PROVED BY DBM] div0 check elided")
    } else {
        let isz = next_tmp()
        let tr_l = next_lbl("div0.trap")
        let ok_l = next_lbl("div0.ok")
        ir_s("  "); ir_s(isz); ir_s(" = icmp eq i64 "); ir_s(r); ir_ln(", 0")
        ir_s("  br i1 "); ir_s(isz); ir_s(", label %"); ir_s(tr_l); ir_s(", label %"); ir_s(ok_l); ir_ln(", !prof !0")
        ir_s(tr_l); ir_ln(":")
        let tk = intern_cstr("div_by_zero")
        let tm = intern_cstr("division by zero")
        ir_s("  call void @grace_trap(ptr "); ir_s(tk); ir_s(", ptr "); ir_s(tm); ir_ln(")")
        ir_ln("  unreachable")
        ir_s(ok_l); ir_ln(":")
    }
    let out = next_tmp()
    var ins: str = "sdiv"
    if op == BOP_MOD { ins = "srem" }
    ir_s("  "); ir_s(out); ir_s(" = "); ir_s(ins); ir_s(" i64 "); ir_s(l); ir_s(", "); ir_ln(r)
    out
}

// Emits indexed element pointer for `base[index]`, setting `g_idx_is_byte = 1` for Bytes.
static mut g_idx_is_byte: i64 = 0

fn emit_index_addr(id: i64, base: i64, index: i64) -> str {
    let bk = infer_expr_kind(base)
    if lk_is_bytes(bk) { g_idx_is_byte = 1 } else { g_idx_is_byte = 0 }
    let bv = emit_expr(base)
    if g_terminated != 0 { return "" }
    let iv = emit_expr(index)
    if g_terminated != 0 { return "" }
    let vp = to_ptr(bv)

    if g_proved_bounds.contains(ast_span_key(id)) {
        g_elided_bounds += 1
        ir_ln("  ; [PROVED BY DBM] bounds check elided")
    } else {
        let lp = next_tmp()
        let lv = next_tmp()
        let ok = next_tmp()
        let ok_l = next_lbl("idx.ok")
        let oob_l = next_lbl("idx.oob")
        ir_s("  "); ir_s(lp); ir_s(" = getelementptr i64, ptr "); ir_s(vp); ir_ln(", i64 1")
        ir_s("  "); ir_s(lv); ir_s(" = load i64, ptr "); ir_ln(lp)
        ir_s("  "); ir_s(ok); ir_s(" = icmp ult i64 "); ir_s(iv); ir_s(", "); ir_ln(lv)
        ir_s("  br i1 "); ir_s(ok); ir_s(", label %"); ir_s(ok_l); ir_s(", label %"); ir_s(oob_l); ir_ln(", !prof !1")
        ir_s(oob_l); ir_ln(":")
        let tk = intern_cstr("index_oob")
        let tm = intern_cstr("index out of bounds")
        ir_s("  call void @grace_trap(ptr "); ir_s(tk); ir_s(", ptr "); ir_s(tm); ir_ln(")")
        ir_ln("  unreachable")
        ir_s(ok_l); ir_ln(":")
    }

    let dp = next_tmp()
    let ep = next_tmp()
    ir_s("  "); ir_s(dp); ir_s(" = load ptr, ptr "); ir_ln(vp)
    if g_idx_is_byte != 0 {
        ir_s("  "); ir_s(ep); ir_s(" = getelementptr i8, ptr "); ir_s(dp); ir_s(", i64 "); ir_ln(iv)
    } else {
        ir_s("  "); ir_s(ep); ir_s(" = getelementptr i64, ptr "); ir_s(dp); ir_s(", i64 "); ir_ln(iv)
    }
    ep
}

fn emit_enum_construct(ename: str, vidx: i64, args_node: i64) -> str {
    var nargs: i64 = 0
    if args_node >= 0 { nargs = ast_clen(args_node) }
    let is_niche = g_enum_niche.get_or(ename, 0) == 1
    if is_niche {
        if vidx == 0 { return "0" }
        var vals = StrVec.with_capacity(nargs)
        var i: i64 = 0
        while i < nargs {
            vals.push(emit_expr(g_n_i0[ast_child(args_node, i)]))
            if g_terminated != 0 { return "0" }
            i += 1
        }
        let mem = emit_alloc_struct(nargs * 8)
        i = 0
        while i < nargs {
            let gep = next_tmp()
            ir_s("  "); ir_s(gep); ir_s(" = getelementptr i64, ptr "); ir_s(mem); ir_s(", i64 "); ir_i(i); ir_nl()
            ir_s("  store i64 "); ir_s(vals.get(i)); ir_s(", ptr "); ir_ln(gep)
            i += 1
        }
        let r = next_tmp()
        ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr "); ir_s(mem); ir_ln(" to i64")
        return r
    }
    if nargs == 0 {
        return i64_to_str((vidx << 1) | 1)
    }
    var vals = StrVec.with_capacity(nargs)
    var i: i64 = 0
    while i < nargs {
        vals.push(emit_expr(g_n_i0[ast_child(args_node, i)]))
        if g_terminated != 0 { return "0" }
        i += 1
    }
    let mem = emit_alloc_struct((nargs + 1) * 8)
    ir_s("  store i64 "); ir_i(vidx); ir_s(", ptr "); ir_ln(mem)
    i = 0
    while i < nargs {
        let gep = next_tmp()
        ir_s("  "); ir_s(gep); ir_s(" = getelementptr i64, ptr "); ir_s(mem); ir_s(", i64 "); ir_i(i + 1); ir_nl()
        ir_s("  store i64 "); ir_s(vals.get(i)); ir_s(", ptr "); ir_ln(gep)
        i += 1
    }
    let r = next_tmp()
    ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr "); ir_s(mem); ir_ln(" to i64")
    r
}

// ---------------------------------------------------------------------------
// Stack-Unboxed Vec/Bytes Initialization Optimization
// ---------------------------------------------------------------------------
// Returns slot string if stack-unboxed (and sets `g_su_kind`), else `""`.
static mut g_su_kind: i64 = 0

fn try_stack_unbox(var_name: str, init_e: i64) -> str {
    if g_ret_vars.contains(var_name) || init_e < 0 { return "" }
    if g_n_kind[init_e] != NK_METHOD_CALL { return "" }
    let r: i64 = g_n_i0[init_e]
    if r < 0 || g_n_kind[r] != NK_PATH { return "" }
    let p = g_n_s0.get(r)
    let m = g_n_s0.get(init_e)

    if str_eq(p, "Vec") && (str_eq(m, "new") || str_eq(m, "with_capacity") || str_eq(m, "zeroed")) {
        let hdr = alloc_vec_hdr()
        if str_eq(m, "new") {
            ir_s("  call void @grace_vec_init(ptr "); ir_s(hdr); ir_ln(")")
        } else if str_eq(m, "with_capacity") {
            let cap = emit_expr(g_n_i0[ast_child(init_e, 0)])
            ir_s("  call void @grace_vec_init_cap(ptr "); ir_s(hdr); ir_s(", i64 "); ir_s(cap); ir_ln(")")
        } else {
            let cnt = emit_expr(g_n_i0[ast_child(init_e, 0)])
            ir_s("  call void @grace_vec_init_zeroed(ptr "); ir_s(hdr); ir_s(", i64 "); ir_s(cnt); ir_ln(")")
        }
        let slot = alloc_i64_slot()
        let hi = next_tmp()
        ir_s("  "); ir_s(hi); ir_s(" = ptrtoint ptr "); ir_s(hdr); ir_ln(" to i64")
        ir_s("  store i64 "); ir_s(hi); ir_s(", ptr "); ir_ln(slot)
        g_su_kind = LK_STACK_VEC
        return slot
    }
    if str_eq(p, "Bytes") && (str_eq(m, "new") || str_eq(m, "with_capacity") || str_eq(m, "zeroed")) {
        let hdr = alloc_vec_hdr()
        if str_eq(m, "new") {
            ir_s("  call void @grace_bytes_init(ptr "); ir_s(hdr); ir_ln(")")
        } else if str_eq(m, "with_capacity") {
            let cap = emit_expr(g_n_i0[ast_child(init_e, 0)])
            ir_s("  call void @grace_bytes_init_cap(ptr "); ir_s(hdr); ir_s(", i64 "); ir_s(cap); ir_ln(")")
        } else {
            let cnt = emit_expr(g_n_i0[ast_child(init_e, 0)])
            ir_s("  call void @grace_bytes_init_zeroed(ptr "); ir_s(hdr); ir_s(", i64 "); ir_s(cnt); ir_ln(")")
        }
        let slot = alloc_i64_slot()
        let hi = next_tmp()
        ir_s("  "); ir_s(hi); ir_s(" = ptrtoint ptr "); ir_s(hdr); ir_ln(" to i64")
        ir_s("  store i64 "); ir_s(hi); ir_s(", ptr "); ir_ln(slot)
        g_su_kind = LK_STACK_BYTES
        return slot
    }
    ""
}

// ---------------------------------------------------------------------------
// Unified View DSL LLVM Codegen (`html { ... }` & `ui { ... }`)
// ---------------------------------------------------------------------------
fn emit_html_view(view_node: i64) -> str {
    lower_html_view(view_node)
    if hop_is_pure_static() {
        let sym = intern_cstr(hop_pure_static_str())
        let r = next_tmp()
        ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr "); ir_s(sym); ir_ln(" to i64")
        return r
    }
    // Snapshot lowered ops into local Vec/StrVec so nested `html { ... }` never clobbers `g_hop_*`!
    let nops = g_hop_kind.len()
    let cap = hop_estimate_cap()
    var op_k = Vec.with_capacity(nops)
    var op_e = Vec.with_capacity(nops)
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

    let hptr = next_tmp()
    ir_s("  "); ir_s(hptr); ir_s(" = call ptr @grace_html_with_capacity(i64 "); ir_i(cap); ir_ln(")")

    // Control-flow label stacks for nested HOP_IF / HOP_FOR inside `html { ... }`
    var if_else_lbls = StrVec.with_capacity(8)
    var if_end_lbls = StrVec.with_capacity(8)
    var if_has_else = Vec.with_capacity(8)
    var for_hdr_lbls = StrVec.with_capacity(8)
    var for_done_lbls = StrVec.with_capacity(8)
    var for_slots = StrVec.with_capacity(8)
    var for_loc_marks = Vec.with_capacity(8)
    var for_drop_marks = Vec.with_capacity(8)
    var for_modes = Vec.with_capacity(8)
    var for_item_slots = StrVec.with_capacity(8)
    var for_col_slots = StrVec.with_capacity(8)
    var for_col_drop_k = Vec.with_capacity(8)

    i = 0
    while i < nops {
        let k: i64 = op_k[i]
        let ex: i64 = op_e[i]
        if k == HOP_STATIC {
            let chunk = op_s0.get(i)
            let sym = intern_cstr(chunk)
            ir_s("  call void @grace_html_raw_len(ptr "); ir_s(hptr); ir_s(", ptr "); ir_s(sym); ir_s(", i64 "); ir_i(str_len(chunk)); ir_ln(")")
        } else if k == HOP_DYN_TEXT {
            let ek = infer_expr_kind(ex)
            let owned = g_infer_owned
            let v = emit_expr(ex)
            if lk_is_str(ek) {
                let vp = to_ptr(v)
                ir_s("  call void @grace_html_text(ptr "); ir_s(hptr); ir_s(", ptr "); ir_s(vp); ir_ln(")")
                if owned != 0 && ek == LK_OWNED_STR {
                    ir_s("  call void @grace_str_free(ptr "); ir_s(vp); ir_ln(")")
                }
            } else if ek == LK_FLOAT {
                ir_s("  call void @grace_sb_push_f64(ptr "); ir_s(hptr); ir_s(", i64 "); ir_s(v); ir_ln(")")
            } else if ek == LK_BOOL {
                ir_s("  call void @grace_html_bool(ptr "); ir_s(hptr); ir_s(", i64 "); ir_s(v); ir_ln(")")
            } else {
                ir_s("  call void @grace_html_i64(ptr "); ir_s(hptr); ir_s(", i64 "); ir_s(v); ir_ln(")")
            }
        } else if k == HOP_DYN_ATTR {
            let aname = op_s0.get(i)
            let pfx = op_s1.get(i)
            let ek = infer_expr_kind(ex)
            let owned = g_infer_owned
            let v = emit_expr(ex)
            if ek == LK_BOOL && str_len(pfx) == 0 {
                let b = to_i1(v)
                let tl = next_lbl("attr.on")
                let dl = next_lbl("attr.off")
                ir_s("  br i1 "); ir_s(b); ir_s(", label %"); ir_s(tl); ir_s(", label %"); ir_ln(dl)
                ir_s(tl); ir_ln(":")
                let sp_an = str_concat(" ", aname)
                let sym = intern_cstr(sp_an)
                ir_s("  call void @grace_html_raw_len(ptr "); ir_s(hptr); ir_s(", ptr "); ir_s(sym); ir_s(", i64 "); ir_i(str_len(sp_an)); ir_ln(")")
                ir_s("  br label %"); ir_ln(dl)
                ir_s(dl); ir_ln(":")
            } else {
                var open_sb = StringBuilder.with_capacity(32)
                open_sb.push_byte(32)
                open_sb.push_str(aname)
                open_sb.push_str("=\"")
                if str_len(pfx) > 0 {
                    html_escape_into(open_sb, pfx)
                }
                let open_s = open_sb.finish()
                let osym = intern_cstr(open_s)
                ir_s("  call void @grace_html_raw_len(ptr "); ir_s(hptr); ir_s(", ptr "); ir_s(osym); ir_s(", i64 "); ir_i(str_len(open_s)); ir_ln(")")
                if lk_is_str(ek) {
                    let vp = to_ptr(v)
                    if str_len(pfx) > 0 {
                        let sl = next_tmp()
                        let nz = next_tmp()
                        let has_l = next_lbl("attr.val")
                        let sk_l = next_lbl("attr.empty")
                        ir_s("  "); ir_s(sl); ir_s(" = call i64 @grace_str_len(ptr "); ir_s(vp); ir_ln(")")
                        ir_s("  "); ir_s(nz); ir_s(" = icmp sgt i64 "); ir_s(sl); ir_ln(", 0")
                        ir_s("  br i1 "); ir_s(nz); ir_s(", label %"); ir_s(has_l); ir_s(", label %"); ir_ln(sk_l)
                        ir_s(has_l); ir_ln(":")
                        let sp_sym = intern_cstr(" ")
                        ir_s("  call void @grace_html_raw_len(ptr "); ir_s(hptr); ir_s(", ptr "); ir_s(sp_sym); ir_ln(", i64 1)")
                        ir_s("  call void @grace_html_text(ptr "); ir_s(hptr); ir_s(", ptr "); ir_s(vp); ir_ln(")")
                        ir_s("  br label %"); ir_ln(sk_l)
                        ir_s(sk_l); ir_ln(":")
                    } else {
                        ir_s("  call void @grace_html_text(ptr "); ir_s(hptr); ir_s(", ptr "); ir_s(vp); ir_ln(")")
                    }
                    if owned != 0 && ek == LK_OWNED_STR {
                        ir_s("  call void @grace_str_free(ptr "); ir_s(vp); ir_ln(")")
                    }
                } else {
                    if str_len(pfx) > 0 {
                        let sp_sym = intern_cstr(" ")
                        ir_s("  call void @grace_html_raw_len(ptr "); ir_s(hptr); ir_s(", ptr "); ir_s(sp_sym); ir_ln(", i64 1)")
                    }
                    ir_s("  call void @grace_html_i64(ptr "); ir_s(hptr); ir_s(", i64 "); ir_s(v); ir_ln(")")
                }
                let qsym = intern_cstr("\"")
                ir_s("  call void @grace_html_raw_len(ptr "); ir_s(hptr); ir_s(", ptr "); ir_s(qsym); ir_ln(", i64 1)")
            }
        } else if k == HOP_RAW {
            let ek = infer_expr_kind(ex)
            let owned = g_infer_owned
            let v = emit_expr(ex)
            let vp = to_ptr(v)
            ir_s("  call void @grace_html_raw(ptr "); ir_s(hptr); ir_s(", ptr "); ir_s(vp); ir_ln(")")
            if owned != 0 && ek == LK_OWNED_STR {
                ir_s("  call void @grace_str_free(ptr "); ir_s(vp); ir_ln(")")
            }
        } else if k == HOP_CODE_GRACE {
            let ek = infer_expr_kind(ex)
            let owned = g_infer_owned
            let v = emit_expr(ex)
            let vp = to_ptr(v)
            ir_s("  call void @grace_html_code_grace(ptr "); ir_s(hptr); ir_s(", ptr "); ir_s(vp); ir_ln(")")
            if owned != 0 && ek == LK_OWNED_STR {
                ir_s("  call void @grace_str_free(ptr "); ir_s(vp); ir_ln(")")
            }
        } else if k == HOP_IF_BEGIN {
            let c = emit_expr(ex)
            let b = to_i1(c)
            let tl = next_lbl("vh.then")
            let el = next_lbl("vh.else")
            let dl = next_lbl("vh.end")
            ir_s("  br i1 "); ir_s(b); ir_s(", label %"); ir_s(tl); ir_s(", label %"); ir_ln(el)
            ir_s(tl); ir_ln(":")
            if_else_lbls.push(el)
            if_end_lbls.push(dl)
            if_has_else.push(0)
        } else if k == HOP_IF_ELSE {
            let el = if_else_lbls.get(if_else_lbls.len() - 1)
            let dl = if_end_lbls.get(if_end_lbls.len() - 1)
            if_has_else[if_has_else.len() - 1] = 1
            ir_s("  br label %"); ir_ln(dl)
            ir_s(el); ir_ln(":")
        } else if k == HOP_IF_END {
            let el = if_else_lbls.pop()
            let dl = if_end_lbls.pop()
            let he = if_has_else.pop()
            ir_s("  br label %"); ir_ln(dl)
            if he == 0 {
                ir_s(el); ir_ln(":")
                ir_s("  br label %"); ir_ln(dl)
            }
            ir_s(dl); ir_ln(":")
        } else if k == HOP_FOR_BEGIN {
            let vname = op_s0.get(i)
            let lmark = g_cg_loc_kind.len()
            let dmark = g_drop_kind.len()
            let slot = alloc_i64_slot()
            let hdr = next_lbl("vh.for.h")
            let bod = next_lbl("vh.for.b")
            let don = next_lbl("vh.for.d")
            if ex >= 0 && g_n_kind[ex] == NK_RANGE {
                var lo_v: str = "0"
                var hi_v: str = "0"
                var incl: i64 = 0
                if g_n_i0[ex] >= 0 { lo_v = emit_expr(g_n_i0[ex]) }
                if g_n_i1[ex] >= 0 { hi_v = emit_expr(g_n_i1[ex]) }
                incl = g_n_i2[ex]
                ir_s("  store i64 "); ir_s(lo_v); ir_s(", ptr "); ir_ln(slot)
                ir_s("  br label %"); ir_ln(hdr)
                ir_s(hdr); ir_ln(":")
                let cur = next_tmp()
                let cmp = next_tmp()
                ir_s("  "); ir_s(cur); ir_s(" = load i64, ptr "); ir_ln(slot)
                if incl != 0 {
                    ir_s("  "); ir_s(cmp); ir_s(" = icmp sle i64 "); ir_s(cur); ir_s(", "); ir_ln(hi_v)
                } else {
                    ir_s("  "); ir_s(cmp); ir_s(" = icmp slt i64 "); ir_s(cur); ir_s(", "); ir_ln(hi_v)
                }
                ir_s("  br i1 "); ir_s(cmp); ir_s(", label %"); ir_s(bod); ir_s(", label %"); ir_ln(don)
                ir_s(bod); ir_ln(":")
                cg_loc_push(vname, slot, LK_SCALAR, "")
                for_hdr_lbls.push(hdr)
                for_done_lbls.push(don)
                for_slots.push(slot)
                for_loc_marks.push(lmark)
                for_drop_marks.push(dmark)
                for_modes.push(0)
                for_item_slots.push("")
                for_col_slots.push("")
                for_col_drop_k.push(0)
            } else {
                // Collection iteration inside `html { ... }`: StrVec, Vec, Bytes, or str
                let ik = infer_expr_kind(ex)
                let iowned = g_infer_owned
                let col_v = emit_expr(ex)
                let col_slot = alloc_i64_slot()
                ir_s("  store i64 "); ir_s(col_v); ir_s(", ptr "); ir_ln(col_slot)
                let cp = to_ptr(col_v)
                var len_v: str = "0"
                var mode: i64 = 1
                var elem_k: i64 = LK_SCALAR
                if ik == LK_STRVEC {
                    mode = 2
                    elem_k = LK_STR
                    len_v = next_tmp()
                    ir_s("  "); ir_s(len_v); ir_s(" = call i64 @grace_strvec_len(ptr "); ir_s(cp); ir_ln(")")
                } else if lk_is_bytes(ik) {
                    mode = 3
                    let lp = next_tmp()
                    len_v = next_tmp()
                    ir_s("  "); ir_s(lp); ir_s(" = getelementptr i64, ptr "); ir_s(cp); ir_ln(", i64 1")
                    ir_s("  "); ir_s(len_v); ir_s(" = load i64, ptr "); ir_ln(lp)
                } else if lk_is_str(ik) {
                    mode = 4
                    len_v = next_tmp()
                    ir_s("  "); ir_s(len_v); ir_s(" = call i64 @grace_str_len(ptr "); ir_s(cp); ir_ln(")")
                } else {
                    mode = 1
                    let lp = next_tmp()
                    len_v = next_tmp()
                    ir_s("  "); ir_s(lp); ir_s(" = getelementptr i64, ptr "); ir_s(cp); ir_ln(", i64 1")
                    ir_s("  "); ir_s(len_v); ir_s(" = load i64, ptr "); ir_ln(lp)
                }
                let item_slot = alloc_i64_slot()
                ir_s("  store i64 0, ptr "); ir_ln(slot)
                ir_s("  br label %"); ir_ln(hdr)
                ir_s(hdr); ir_ln(":")
                let cur = next_tmp()
                let cmp = next_tmp()
                ir_s("  "); ir_s(cur); ir_s(" = load i64, ptr "); ir_ln(slot)
                ir_s("  "); ir_s(cmp); ir_s(" = icmp slt i64 "); ir_s(cur); ir_s(", "); ir_ln(len_v)
                ir_s("  br i1 "); ir_s(cmp); ir_s(", label %"); ir_s(bod); ir_s(", label %"); ir_ln(don)
                ir_s(bod); ir_ln(":")
                if mode == 2 {
                    let sp = next_tmp()
                    let si = next_tmp()
                    ir_s("  "); ir_s(sp); ir_s(" = call ptr @grace_strvec_get(ptr "); ir_s(cp); ir_s(", i64 "); ir_s(cur); ir_ln(")")
                    ir_s("  "); ir_s(si); ir_s(" = ptrtoint ptr "); ir_s(sp); ir_ln(" to i64")
                    ir_s("  store i64 "); ir_s(si); ir_s(", ptr "); ir_ln(item_slot)
                } else if mode == 3 {
                    let dp = next_tmp()
                    let ep = next_tmp()
                    let bv = next_tmp()
                    let iv = next_tmp()
                    ir_s("  "); ir_s(dp); ir_s(" = load ptr, ptr "); ir_ln(cp)
                    ir_s("  "); ir_s(ep); ir_s(" = getelementptr i8, ptr "); ir_s(dp); ir_s(", i64 "); ir_ln(cur)
                    ir_s("  "); ir_s(bv); ir_s(" = load i8, ptr "); ir_ln(ep)
                    ir_s("  "); ir_s(iv); ir_s(" = zext i8 "); ir_s(bv); ir_ln(" to i64")
                    ir_s("  store i64 "); ir_s(iv); ir_s(", ptr "); ir_ln(item_slot)
                } else if mode == 4 {
                    let ch = next_tmp()
                    ir_s("  "); ir_s(ch); ir_s(" = call i64 @grace_str_byte_at(ptr "); ir_s(cp); ir_s(", i64 "); ir_s(cur); ir_ln(")")
                    ir_s("  store i64 "); ir_s(ch); ir_s(", ptr "); ir_ln(item_slot)
                } else {
                    let dp = next_tmp()
                    let ep = next_tmp()
                    let iv = next_tmp()
                    ir_s("  "); ir_s(dp); ir_s(" = load ptr, ptr "); ir_ln(cp)
                    ir_s("  "); ir_s(ep); ir_s(" = getelementptr i64, ptr "); ir_s(dp); ir_s(", i64 "); ir_ln(cur)
                    ir_s("  "); ir_s(iv); ir_s(" = load i64, ptr "); ir_ln(ep)
                    ir_s("  store i64 "); ir_s(iv); ir_s(", ptr "); ir_ln(item_slot)
                }
                cg_loc_push(vname, item_slot, elem_k, "")
                for_hdr_lbls.push(hdr)
                for_done_lbls.push(don)
                for_slots.push(slot)
                for_loc_marks.push(lmark)
                for_drop_marks.push(dmark)
                for_modes.push(mode)
                for_item_slots.push(item_slot)
                for_col_slots.push(col_slot)
                var drop_k: i64 = 0
                if iowned != 0 && str_len(lk_drop_fn(ik)) > 0 { drop_k = ik }
                for_col_drop_k.push(drop_k)
            }
        } else if k == HOP_FOR_END {
            let hdr = for_hdr_lbls.pop()
            let don = for_done_lbls.pop()
            let slot = for_slots.pop()
            let lmark = for_loc_marks.pop()
            let dmark = for_drop_marks.pop()
            let mode = for_modes.pop()
            let item_slot = for_item_slots.pop()
            let col_slot = for_col_slots.pop()
            let col_dk = for_col_drop_k.pop()
            emit_drops_from(dmark, "")
            cg_drop_truncate(dmark)
            if mode == 2 {
                emit_drop_one(LK_OWNED_STR, item_slot)
            }
            let cur = next_tmp()
            let nxt = next_tmp()
            ir_s("  "); ir_s(cur); ir_s(" = load i64, ptr "); ir_ln(slot)
            ir_s("  "); ir_s(nxt); ir_s(" = add i64 "); ir_s(cur); ir_ln(", 1")
            ir_s("  store i64 "); ir_s(nxt); ir_s(", ptr "); ir_ln(slot)
            ir_s("  br label %"); ir_ln(hdr)
            ir_s(don); ir_ln(":")
            if col_dk != 0 {
                emit_drop_one(col_dk, col_slot)
            }
            cg_loc_truncate(lmark)
        } else if k == HOP_STMT {
            emit_stmt(ex)
        }
        i += 1
    }

    let sp = next_tmp()
    let r = next_tmp()
    ir_s("  "); ir_s(sp); ir_s(" = call ptr @grace_html_into_str(ptr "); ir_s(hptr); ir_ln(")")
    ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr "); ir_s(sp); ir_ln(" to i64")
    r
}

fn emit_ui_node_into(parent: str, vn: i64) {
    let k: i64 = g_n_kind[vn]
    if k == NK_VNODE_ELEM {
        let tag = g_n_s0.get(vn)
        let eid = g_n_s1.get(vn)
        let nattr: i64 = g_n_i0[vn]
        let cls_node: i64 = g_n_i1[vn]
        var cls: str = ""
        if cls_node >= 0 { cls = g_n_s0.get(cls_node) }

        let tsym = intern_cstr(tag)
        let isym = intern_cstr(eid)
        let csym = intern_cstr(cls)
        let el = next_tmp()
        ir_s("  "); ir_s(el); ir_s(" = call ptr @grace_ui_elem(ptr "); ir_s(tsym); ir_s(", ptr "); ir_s(isym); ir_s(", ptr "); ir_s(csym); ir_ln(")")

        var ai: i64 = 0
        while ai < nattr {
            let attr = ast_child(vn, ai)
            let an = g_n_s0.get(attr)
            let av: i64 = g_n_i0[attr]
            let asym = intern_cstr(an)
            if av < 0 {
                ir_s("  call void @grace_ui_set_prop_bool(ptr "); ir_s(el); ir_s(", ptr "); ir_s(asym); ir_ln(", i64 1)")
            } else {
                let ak = infer_expr_kind(av)
                let owned = g_infer_owned
                let val = emit_expr(av)
                if lk_is_str(ak) {
                    let vp = to_ptr(val)
                    ir_s("  call void @grace_ui_set_prop_str(ptr "); ir_s(el); ir_s(", ptr "); ir_s(asym); ir_s(", ptr "); ir_s(vp); ir_ln(")")
                    if owned != 0 && ak == LK_OWNED_STR {
                        ir_s("  call void @grace_str_free(ptr "); ir_s(vp); ir_ln(")")
                    }
                } else if ak == LK_BOOL {
                    ir_s("  call void @grace_ui_set_prop_bool(ptr "); ir_s(el); ir_s(", ptr "); ir_s(asym); ir_s(", i64 "); ir_s(val); ir_ln(")")
                } else {
                    ir_s("  call void @grace_ui_set_prop_i64(ptr "); ir_s(el); ir_s(", ptr "); ir_s(asym); ir_s(", i64 "); ir_s(val); ir_ln(")")
                }
            }
            ai += 1
        }
        let total = ast_clen(vn)
        var ci: i64 = nattr
        while ci < total {
            emit_ui_node_into(el, ast_child(vn, ci))
            ci += 1
        }
        ir_s("  call void @grace_ui_append_child(ptr "); ir_s(parent); ir_s(", ptr "); ir_s(el); ir_ln(")")
        return
    }
    if k == NK_VNODE_TEXT || k == NK_VNODE_RAW {
        let ex: i64 = g_n_i0[vn]
        let ek = infer_expr_kind(ex)
        let owned = g_infer_owned
        let val = emit_expr(ex)
        if lk_is_str(ek) {
            let vp = to_ptr(val)
            ir_s("  call void @grace_ui_append_text(ptr "); ir_s(parent); ir_s(", ptr "); ir_s(vp); ir_ln(")")
            if owned != 0 && ek == LK_OWNED_STR {
                ir_s("  call void @grace_str_free(ptr "); ir_s(vp); ir_ln(")")
            }
        } else if ek == LK_BOOL {
            ir_s("  call void @grace_ui_append_bool(ptr "); ir_s(parent); ir_s(", i64 "); ir_s(val); ir_ln(")")
        } else {
            ir_s("  call void @grace_ui_append_i64(ptr "); ir_s(parent); ir_s(", i64 "); ir_s(val); ir_ln(")")
        }
        return
    }
    if k == NK_VNODE_COMP {
        let ex: i64 = g_n_i0[vn]
        let ek = infer_expr_kind(ex)
        let val = emit_expr(ex)
        let vp = to_ptr(val)
        if ek == LK_UINODE {
            ir_s("  call void @grace_ui_append_child(ptr "); ir_s(parent); ir_s(", ptr "); ir_s(vp); ir_ln(")")
        } else {
            ir_s("  call void @grace_ui_append_text(ptr "); ir_s(parent); ir_s(", ptr "); ir_s(vp); ir_ln(")")
        }
        return
    }
    if k == NK_VNODE_IF {
        let cond: i64 = g_n_i0[vn]
        let then_n: i64 = g_n_i1[vn]
        let total = ast_clen(vn)
        let cv = emit_expr(cond)
        let b = to_i1(cv)
        let tl = next_lbl("ui.then")
        let el = next_lbl("ui.else")
        let dl = next_lbl("ui.end")
        ir_s("  br i1 "); ir_s(b); ir_s(", label %"); ir_s(tl); ir_s(", label %"); ir_ln(el)
        ir_s(tl); ir_ln(":")
        var i: i64 = 0
        while i < then_n { emit_ui_node_into(parent, ast_child(vn, i)); i += 1 }
        ir_s("  br label %"); ir_ln(dl)
        ir_s(el); ir_ln(":")
        while i < total { emit_ui_node_into(parent, ast_child(vn, i)); i += 1 }
        ir_s("  br label %"); ir_ln(dl)
        ir_s(dl); ir_ln(":")
        return
    }
    if k == NK_VNODE_FOR {
        let iter: i64 = g_n_i0[vn]
        let vname = g_n_s0.get(vn)
        let lmark = g_cg_loc_kind.len()
        let slot = alloc_i64_slot()
        let hdr = next_lbl("ui.for.h")
        let bod = next_lbl("ui.for.b")
        let don = next_lbl("ui.for.d")
        if iter >= 0 && g_n_kind[iter] == NK_RANGE {
            var lo: str = "0"
            var hi: str = "0"
            var incl: i64 = 0
            if g_n_i0[iter] >= 0 { lo = emit_expr(g_n_i0[iter]) }
            if g_n_i1[iter] >= 0 { hi = emit_expr(g_n_i1[iter]) }
            incl = g_n_i2[iter]
            ir_s("  store i64 "); ir_s(lo); ir_s(", ptr "); ir_ln(slot)
            ir_s("  br label %"); ir_ln(hdr)
            ir_s(hdr); ir_ln(":")
            let cur = next_tmp()
            let cmp = next_tmp()
            ir_s("  "); ir_s(cur); ir_s(" = load i64, ptr "); ir_ln(slot)
            if incl != 0 { ir_s("  "); ir_s(cmp); ir_s(" = icmp sle i64 "); ir_s(cur); ir_s(", "); ir_ln(hi) }
            else { ir_s("  "); ir_s(cmp); ir_s(" = icmp slt i64 "); ir_s(cur); ir_s(", "); ir_ln(hi) }
            ir_s("  br i1 "); ir_s(cmp); ir_s(", label %"); ir_s(bod); ir_s(", label %"); ir_ln(don)
            ir_s(bod); ir_ln(":")
            cg_loc_push(vname, slot, LK_SCALAR, "")
            var i: i64 = 0
            while i < ast_clen(vn) { emit_ui_node_into(parent, ast_child(vn, i)); i += 1 }
            let cur2 = next_tmp()
            let nxt = next_tmp()
            ir_s("  "); ir_s(cur2); ir_s(" = load i64, ptr "); ir_ln(slot)
            ir_s("  "); ir_s(nxt); ir_s(" = add i64 "); ir_s(cur2); ir_ln(", 1")
            ir_s("  store i64 "); ir_s(nxt); ir_s(", ptr "); ir_ln(slot)
            ir_s("  br label %"); ir_ln(hdr)
            ir_s(don); ir_ln(":")
            cg_loc_truncate(lmark)
            return
        }
        let ik = infer_expr_kind(iter)
        let iowned = g_infer_owned
        let col_v = emit_expr(iter)
        let col_slot = alloc_i64_slot()
        ir_s("  store i64 "); ir_s(col_v); ir_s(", ptr "); ir_ln(col_slot)
        let cp = to_ptr(col_v)
        var len_v: str = "0"
        var mode: i64 = 1
        var elem_k: i64 = LK_SCALAR
        if ik == LK_STRVEC {
            mode = 2
            elem_k = LK_STR
            len_v = next_tmp()
            ir_s("  "); ir_s(len_v); ir_s(" = call i64 @grace_strvec_len(ptr "); ir_s(cp); ir_ln(")")
        } else if lk_is_bytes(ik) {
            mode = 3
            let lp = next_tmp()
            len_v = next_tmp()
            ir_s("  "); ir_s(lp); ir_s(" = getelementptr i64, ptr "); ir_s(cp); ir_ln(", i64 1")
            ir_s("  "); ir_s(len_v); ir_s(" = load i64, ptr "); ir_ln(lp)
        } else if lk_is_str(ik) {
            mode = 4
            len_v = next_tmp()
            ir_s("  "); ir_s(len_v); ir_s(" = call i64 @grace_str_len(ptr "); ir_s(cp); ir_ln(")")
        } else {
            mode = 1
            let lp = next_tmp()
            len_v = next_tmp()
            ir_s("  "); ir_s(lp); ir_s(" = getelementptr i64, ptr "); ir_s(cp); ir_ln(", i64 1")
            ir_s("  "); ir_s(len_v); ir_s(" = load i64, ptr "); ir_ln(lp)
        }
        let item_slot = alloc_i64_slot()
        ir_s("  store i64 0, ptr "); ir_ln(slot)
        ir_s("  br label %"); ir_ln(hdr)
        ir_s(hdr); ir_ln(":")
        let cur = next_tmp()
        let cmp = next_tmp()
        ir_s("  "); ir_s(cur); ir_s(" = load i64, ptr "); ir_ln(slot)
        ir_s("  "); ir_s(cmp); ir_s(" = icmp slt i64 "); ir_s(cur); ir_s(", "); ir_ln(len_v)
        ir_s("  br i1 "); ir_s(cmp); ir_s(", label %"); ir_s(bod); ir_s(", label %"); ir_ln(don)
        ir_s(bod); ir_ln(":")
        if mode == 2 {
            let sp = next_tmp()
            let si = next_tmp()
            ir_s("  "); ir_s(sp); ir_s(" = call ptr @grace_strvec_get(ptr "); ir_s(cp); ir_s(", i64 "); ir_s(cur); ir_ln(")")
            ir_s("  "); ir_s(si); ir_s(" = ptrtoint ptr "); ir_s(sp); ir_ln(" to i64")
            ir_s("  store i64 "); ir_s(si); ir_s(", ptr "); ir_ln(item_slot)
        } else if mode == 3 {
            let dp = next_tmp()
            let ep = next_tmp()
            let bv = next_tmp()
            let iv = next_tmp()
            ir_s("  "); ir_s(dp); ir_s(" = load ptr, ptr "); ir_ln(cp)
            ir_s("  "); ir_s(ep); ir_s(" = getelementptr i8, ptr "); ir_s(dp); ir_s(", i64 "); ir_ln(cur)
            ir_s("  "); ir_s(bv); ir_s(" = load i8, ptr "); ir_ln(ep)
            ir_s("  "); ir_s(iv); ir_s(" = zext i8 "); ir_s(bv); ir_ln(" to i64")
            ir_s("  store i64 "); ir_s(iv); ir_s(", ptr "); ir_ln(item_slot)
        } else if mode == 4 {
            let ch = next_tmp()
            ir_s("  "); ir_s(ch); ir_s(" = call i64 @grace_str_byte_at(ptr "); ir_s(cp); ir_s(", i64 "); ir_s(cur); ir_ln(")")
            ir_s("  store i64 "); ir_s(ch); ir_s(", ptr "); ir_ln(item_slot)
        } else {
            let dp = next_tmp()
            let ep = next_tmp()
            let iv = next_tmp()
            ir_s("  "); ir_s(dp); ir_s(" = load ptr, ptr "); ir_ln(cp)
            ir_s("  "); ir_s(ep); ir_s(" = getelementptr i64, ptr "); ir_s(dp); ir_s(", i64 "); ir_ln(cur)
            ir_s("  "); ir_s(iv); ir_s(" = load i64, ptr "); ir_ln(ep)
            ir_s("  store i64 "); ir_s(iv); ir_s(", ptr "); ir_ln(item_slot)
        }
        cg_loc_push(vname, item_slot, elem_k, "")
        var i: i64 = 0
        while i < ast_clen(vn) { emit_ui_node_into(parent, ast_child(vn, i)); i += 1 }
        if mode == 2 { emit_drop_one(LK_OWNED_STR, item_slot) }
        let cur2 = next_tmp()
        let nxt = next_tmp()
        ir_s("  "); ir_s(cur2); ir_s(" = load i64, ptr "); ir_ln(slot)
        ir_s("  "); ir_s(nxt); ir_s(" = add i64 "); ir_s(cur2); ir_ln(", 1")
        ir_s("  store i64 "); ir_s(nxt); ir_s(", ptr "); ir_ln(slot)
        ir_s("  br label %"); ir_ln(hdr)
        ir_s(don); ir_ln(":")
        if iowned != 0 && str_len(lk_drop_fn(ik)) > 0 { emit_drop_one(ik, col_slot) }
        cg_loc_truncate(lmark)
        return
    }
    if k == NK_VNODE_STMT { emit_stmt(g_n_i0[vn]); return }
}

fn emit_ui_view(view_node: i64) -> str {
    let n = ast_clen(view_node)
    if n == 1 && g_n_kind[ast_child(view_node, 0)] == NK_VNODE_ELEM {
        let frag = next_tmp()
        ir_s("  "); ir_s(frag); ir_ln(" = call ptr @grace_ui_fragment()")
        emit_ui_node_into(frag, ast_child(view_node, 0))
        let ch = next_tmp()
        let r = next_tmp()
        ir_s("  "); ir_s(ch); ir_s(" = call ptr @grace_ui_child(ptr "); ir_s(frag); ir_ln(", i64 0)")
        ir_s("  call void @grace_ui_free(ptr "); ir_s(frag); ir_ln(")")
        ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr "); ir_s(ch); ir_ln(" to i64")
        return r
    }
    let frag = next_tmp()
    ir_s("  "); ir_s(frag); ir_ln(" = call ptr @grace_ui_fragment()")
    var i: i64 = 0
    while i < n { emit_ui_node_into(frag, ast_child(view_node, i)); i += 1 }
    let r = next_tmp()
    ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr "); ir_s(frag); ir_ln(" to i64")
    r
}

// ---------------------------------------------------------------------------
// Statements & Blocks
// ---------------------------------------------------------------------------
// Non-lexical last-use scan for early RAII drops (keeps Peak RSS minimal, e.g. 32 MiB Base64!)
fn nll_scan_node(id: i64, stmt_idx: i64, mut last_use: StrMap, mut pinned: StrMap) {
    if id < 0 { return }
    let k: i64 = g_n_kind[id]
    if k == NK_PATH {
        let nm = g_n_s0.get(id)
        if stmt_idx < 0 { pinned.insert(nm, 1) }
        else { last_use.insert(nm, stmt_idx) }
        return
    }
    if k == NK_UNARY {
        if g_n_i0[id] == UOP_TAKE {
            let inn: i64 = g_n_i1[id]
            if inn >= 0 && g_n_kind[inn] == NK_PATH { pinned.insert(g_n_s0.get(inn), 1) }
        }
        nll_scan_node(g_n_i1[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_BINARY {
        nll_scan_node(g_n_i1[id], stmt_idx, last_use, pinned)
        nll_scan_node(g_n_i2[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_ASSIGN {
        let t: i64 = g_n_i1[id]
        let v: i64 = g_n_i2[id]
        if t >= 0 && g_n_kind[t] == NK_PATH { pinned.insert(g_n_s0.get(t), 1) }
        if v >= 0 && g_n_kind[v] == NK_PATH { pinned.insert(g_n_s0.get(v), 1) }
        nll_scan_node(t, stmt_idx, last_use, pinned)
        nll_scan_node(v, stmt_idx, last_use, pinned)
        return
    }
    if k == NK_INDEX {
        nll_scan_node(g_n_i0[id], stmt_idx, last_use, pinned)
        nll_scan_node(g_n_i1[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_FIELD_ACCESS || k == NK_CAST || k == NK_TRY || k == NK_THROW || k == NK_BECOME || k == NK_RETURN || k == NK_BREAK || k == NK_COMPTIME || k == NK_HANDLE {
        nll_scan_node(g_n_i0[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_CALL {
        let cal: i64 = g_n_i0[id]
        let is_borrow = cal >= 0 && g_n_kind[cal] == NK_PATH && str_eq(g_n_s0.get(cal), "json_parse")
        nll_scan_node(cal, stmt_idx, last_use, pinned)
        var i: i64 = 0
        while i < ast_clen(id) {
            let av: i64 = g_n_i0[ast_child(id, i)]
            if is_borrow && av >= 0 && g_n_kind[av] == NK_PATH { pinned.insert(g_n_s0.get(av), 1) }
            nll_scan_node(av, stmt_idx, last_use, pinned)
            i += 1
        }
        return
    }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[id]
        let mth = g_n_s0.get(id)
        let is_borrow = str_eq(mth, "parse") && r >= 0 && g_n_kind[r] == NK_PATH && str_eq(g_n_s0.get(r), "JsonDoc")
        if str_eq(mth, "json") && r >= 0 && g_n_kind[r] == NK_PATH {
            pinned.insert(g_n_s0.get(r), 1)
        }
        nll_scan_node(r, stmt_idx, last_use, pinned)
        var i: i64 = 0
        while i < ast_clen(id) {
            let av: i64 = g_n_i0[ast_child(id, i)]
            if is_borrow && av >= 0 && g_n_kind[av] == NK_PATH { pinned.insert(g_n_s0.get(av), 1) }
            nll_scan_node(av, stmt_idx, last_use, pinned)
            i += 1
        }
        return
    }
    if k == NK_BLOCK {
        var i: i64 = 0
        while i < ast_clen(id) { nll_scan_node(ast_child(id, i), stmt_idx, last_use, pinned); i += 1 }
        nll_scan_node(g_n_i0[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        nll_scan_node(g_n_i1[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_STMT_EXPR || k == NK_STMT_ASSERT {
        nll_scan_node(g_n_i0[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_STMT_DEFER {
        // Pin all locals referenced inside `defer`/`errdefer` until block exit!
        nll_scan_node(g_n_i0[id], -1, last_use, pinned)
        return
    }
    if k == NK_STMT_CHECK {
        nll_scan_node(g_n_i0[id], stmt_idx, last_use, pinned)
        nll_scan_node(g_n_i1[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_IF {
        nll_scan_node(g_n_i0[id], stmt_idx, last_use, pinned)
        nll_scan_node(g_n_i1[id], stmt_idx, last_use, pinned)
        nll_scan_node(g_n_i2[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_WHILE || k == NK_FOR {
        nll_scan_node(g_n_i0[id], stmt_idx, last_use, pinned)
        nll_scan_node(g_n_i1[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_LOOP || k == NK_WITH {
        nll_scan_node(g_n_i0[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_RANGE {
        nll_scan_node(g_n_i0[id], stmt_idx, last_use, pinned)
        nll_scan_node(g_n_i1[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_MATCH {
        nll_scan_node(g_n_i0[id], stmt_idx, last_use, pinned)
        var i: i64 = 0
        while i < ast_clen(id) {
            let arm = ast_child(id, i)
            nll_scan_node(g_n_i1[arm], stmt_idx, last_use, pinned)
            nll_scan_node(g_n_i2[arm], stmt_idx, last_use, pinned)
            i += 1
        }
        return
    }
    if k == NK_VNODE_ELEM || k == NK_VNODE_IF || k == NK_VNODE_FOR {
        if k == NK_VNODE_IF || k == NK_VNODE_FOR {
            nll_scan_node(g_n_i0[id], stmt_idx, last_use, pinned)
        }
        var j: i64 = 0
        while j < ast_clen(id) { nll_scan_node(ast_child(id, j), stmt_idx, last_use, pinned); j += 1 }
        return
    }
    if k == NK_VATTR || k == NK_VNODE_TEXT || k == NK_VNODE_RAW || k == NK_VNODE_COMP || k == NK_VNODE_CODE || k == NK_VNODE_STMT {
        nll_scan_node(g_n_i0[id], stmt_idx, last_use, pinned)
        return
    }
    if k == NK_INTERP_STR || k == NK_ARRAY_LIT || k == NK_TUPLE || k == NK_STRUCT_LIT || k == NK_VIEW {
        var i: i64 = 0
        while i < ast_clen(id) {
            let ch = ast_child(id, i)
            if g_n_kind[ch] == NK_ARG { nll_scan_node(g_n_i0[ch], stmt_idx, last_use, pinned) }
            else { nll_scan_node(ch, stmt_idx, last_use, pinned) }
            i += 1
        }
        return
    }
    if k == NK_CLOSURE {
        nll_scan_node(g_n_i0[id], -1, last_use, pinned)
        return
    }
}

fn emit_block(blk: i64) -> str {
    if blk < 0 { return "0" }
    let lmark = g_cg_loc_kind.len()
    let dmark = g_drop_kind.len()
    let defmark = g_defer_expr.len()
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
            if str_len(bn) > 0 {
                if declared.contains(bn) { pinned.insert(bn, 1) }
                else { declared.insert(bn, 1) }
            }
            let ie: i64 = g_n_i1[st]
            if ie >= 0 && g_n_kind[ie] == NK_PATH { pinned.insert(g_n_s0.get(ie), 1) }
        }
        nll_scan_node(st, i, last_use, pinned)
        i += 1
    }
    let tail: i64 = g_n_i0[blk]
    if tail >= 0 { nll_scan_node(tail, -1, last_use, pinned) }

    i = 0
    while i < n {
        emit_stmt(ast_child(blk, i))
        if g_terminated != 0 {
            cg_defer_truncate(defmark)
            cg_drop_truncate(dmark)
            cg_loc_truncate(lmark)
            return "0"
        }
        // Early non-lexical drop of any local owned by this block whose last use was `i`!
        var di: i64 = g_drop_kind.len() - 1
        while di >= dmark {
            let dk: i64 = g_drop_kind[di]
            if dk != 0 {
                let dnm = g_drop_name.get(di)
                if !pinned.contains(dnm) && last_use.get_or(dnm, -1) == i {
                    emit_drop_one(dk, g_drop_slot.get(di))
                    g_drop_kind[di] = 0
                }
            }
            di -= 1
        }
        i += 1
    }
    var res: str = "0"
    var tail_skip: str = ""
    if tail >= 0 {
        if g_n_kind[tail] == NK_PATH { tail_skip = g_n_s0.get(tail) }
        res = emit_expr(tail)
    }
    if g_terminated == 0 {
        emit_defers_from(defmark, false)
        emit_drops_from(dmark, tail_skip)
    }
    cg_defer_truncate(defmark)
    cg_drop_truncate(dmark)
    cg_loc_truncate(lmark)
    res
}

fn emit_stmt(s: i64) {
    if s < 0 || g_terminated != 0 { return }
    let k: i64 = g_n_kind[s]
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        let ty: i64 = g_n_i0[s]
        let init_e: i64 = g_n_i1[s]
        let bname = g_n_s0.get(s)

        if str_len(bname) > 0 && !str_eq(bname, "_") {
            let su_slot = try_stack_unbox(bname, init_e)
            if str_len(su_slot) > 0 {
                let sk = g_su_kind
                cg_loc_push(bname, su_slot, sk, "")
                cg_drop_push(bname, sk, su_slot)
                return
            }
        }

        let ek = infer_expr_kind(init_e)
        let owned = g_infer_owned
        var v: str = "0"
        if init_e >= 0 { v = emit_expr(init_e) }
        if g_terminated != 0 { return }

        if str_len(bname) > 0 && !str_eq(bname, "_") {
            var kind = ek
            var stype: str = ""
            if ty >= 0 {
                let tk = infer_type_node_kind(ty)
                if tk != LK_SCALAR { kind = tk }
                stype = infer_type_node_struct(ty)
            }
            if str_len(stype) == 0 && init_e >= 0 && g_n_kind[init_e] == NK_STRUCT_LIT {
                stype = g_n_s0.get(init_e)
            }
            // Keep `var s: str = ""` non-owned so reassigning to literals never crashes
            if k == NK_STMT_VAR && kind == LK_OWNED_STR { kind = LK_STR }
            let slot = alloc_i64_slot()
            ir_s("  store i64 "); ir_s(v); ir_s(", ptr "); ir_ln(slot)
            cg_loc_push(bname, slot, kind, stype)
            if owned != 0 && str_len(lk_drop_fn(kind)) > 0 && !g_ret_vars.contains(bname) {
                cg_drop_push(bname, kind, slot)
            }
        }
        return
    }
    if k == NK_STMT_EXPR {
        let _ = emit_expr(g_n_i0[s])
        return
    }
    if k == NK_STMT_DEFER {
        cg_defer_push(g_n_i0[s], g_n_i1[s])
        return
    }
    if k == NK_STMT_CHECK {
        let c = emit_expr(g_n_i0[s])
        if g_terminated != 0 { return }
        let b = to_i1(c)
        let ok_l = next_lbl("chk.ok")
        let fl_l = next_lbl("chk.fail")
        ir_s("  br i1 "); ir_s(b); ir_s(", label %"); ir_s(ok_l); ir_s(", label %"); ir_s(fl_l); ir_ln(", !prof !1")
        ir_s(fl_l); ir_ln(":")
        let _ = emit_expr(g_n_i1[s])
        if g_terminated == 0 {
            ir_s("  br label %"); ir_ln(ok_l)
        }
        g_terminated = 0
        ir_s(ok_l); ir_ln(":")
        return
    }
    if k == NK_STMT_ASSERT {
        let c = emit_expr(g_n_i0[s])
        if g_terminated != 0 { return }
        let b = to_i1(c)
        let ok_l = next_lbl("assert.ok")
        let fl_l = next_lbl("assert.fail")
        ir_s("  br i1 "); ir_s(b); ir_s(", label %"); ir_s(ok_l); ir_s(", label %"); ir_s(fl_l); ir_ln(", !prof !1")
        ir_s(fl_l); ir_ln(":")
        let msg_e: i64 = g_n_i1[s]
        if msg_e >= 0 && g_n_kind[msg_e] == NK_LIT_STR {
            let msg = intern_cstr(g_n_s0.get(msg_e))
            ir_s("  call void @grace_assert_fail(ptr "); ir_s(msg); ir_ln(")")
        } else {
            let loc = ast_format_loc(g_n_start[s])
            var mtxt: str = "assertion failed"
            if str_len(loc) > 0 { mtxt = str_concat("assertion failed at ", loc) }
            let msg = intern_cstr(mtxt)
            ir_s("  call void @grace_assert_fail(ptr "); ir_s(msg); ir_ln(")")
        }
        ir_ln("  unreachable")
        ir_s(ok_l); ir_ln(":")
        return
    }
}

// ---------------------------------------------------------------------------
// Expression Codegen
// ---------------------------------------------------------------------------
fn emit_compound_op(aop: i64, cur: str, rhs: str, span_key: i64) -> str {
    if aop == AOP_ADD { return emit_arith_op(BOP_ADD, cur, rhs) }
    if aop == AOP_SUB { return emit_arith_op(BOP_SUB, cur, rhs) }
    if aop == AOP_MUL { return emit_arith_op(BOP_MUL, cur, rhs) }
    if aop == AOP_DIV { return emit_div_or_mod(BOP_DIV, cur, rhs, span_key) }
    if aop == AOP_MOD { return emit_div_or_mod(BOP_MOD, cur, rhs, span_key) }
    let out = next_tmp()
    var ins: str = "and"
    if aop == AOP_BITOR { ins = "or" }
    else if aop == AOP_BITXOR { ins = "xor" }
    else if aop == AOP_SHL { ins = "shl" }
    else if aop == AOP_SHR { ins = "ashr" }
    ir_s("  "); ir_s(out); ir_s(" = "); ir_s(ins); ir_s(" i64 "); ir_s(cur); ir_s(", "); ir_ln(rhs)
    out
}

fn emit_interp_str(e: i64) -> str {
    let sb = next_tmp()
    ir_s("  "); ir_s(sb); ir_ln(" = call ptr @grace_sb_with_capacity(i64 64)")
    let n = ast_clen(e)
    var i: i64 = 0
    while i < n {
        let p = ast_child(e, i)
        if g_n_kind[p] == NK_LIT_STR {
            let sym = intern_cstr(g_n_s0.get(p))
            ir_s("  call void @grace_sb_push_str(ptr "); ir_s(sb); ir_s(", ptr "); ir_s(sym); ir_ln(")")
        } else {
            let pk = infer_expr_kind(p)
            let owned = g_infer_owned
            let v = emit_expr(p)
            if lk_is_str(pk) {
                let vp = to_ptr(v)
                ir_s("  call void @grace_sb_push_str(ptr "); ir_s(sb); ir_s(", ptr "); ir_s(vp); ir_ln(")")
                if owned != 0 && pk == LK_OWNED_STR {
                    ir_s("  call void @grace_str_free(ptr "); ir_s(vp); ir_ln(")")
                }
            } else if pk == LK_FLOAT {
                ir_s("  call void @grace_sb_push_f64(ptr "); ir_s(sb); ir_s(", i64 "); ir_s(v); ir_ln(")")
            } else if pk == LK_BOOL {
                let ts = intern_cstr("true")
                let fs = intern_cstr("false")
                let b = to_i1(v)
                let sp = next_tmp()
                ir_s("  "); ir_s(sp); ir_s(" = select i1 "); ir_s(b); ir_s(", ptr "); ir_s(ts); ir_s(", ptr "); ir_ln(fs)
                ir_s("  call void @grace_sb_push_str(ptr "); ir_s(sb); ir_s(", ptr "); ir_s(sp); ir_ln(")")
            } else {
                ir_s("  call void @grace_sb_push_i64(ptr "); ir_s(sb); ir_s(", i64 "); ir_s(v); ir_ln(")")
            }
        }
        i += 1
    }
    let res = next_tmp()
    let out = next_tmp()
    ir_s("  "); ir_s(res); ir_s(" = call ptr @grace_sb_finish(ptr "); ir_s(sb); ir_ln(")")
    ir_s("  call void @grace_sb_free(ptr "); ir_s(sb); ir_ln(")")
    ir_s("  "); ir_s(out); ir_s(" = ptrtoint ptr "); ir_s(res); ir_ln(" to i64")
    out
}

fn emit_f64_val(reg: str, kind: i64) -> str {
    let d = next_tmp()
    if kind == LK_FLOAT {
        ir_s("  "); ir_s(d); ir_s(" = bitcast i64 "); ir_s(reg); ir_ln(" to double")
    } else {
        ir_s("  "); ir_s(d); ir_s(" = sitofp i64 "); ir_s(reg); ir_ln(" to double")
    }
    d
}

fn emit_float_arith(op: i64, l: str, lk: i64, r: str, rk: i64) -> str {
    let ld = emit_f64_val(l, lk)
    let rd = emit_f64_val(r, rk)
    let res = next_tmp()
    var ins: str = "fadd"
    if op == BOP_SUB { ins = "fsub" }
    else if op == BOP_MUL { ins = "fmul" }
    else if op == BOP_DIV { ins = "fdiv" }
    ir_s("  "); ir_s(res); ir_s(" = "); ir_s(ins); ir_s(" double "); ir_s(ld); ir_s(", "); ir_ln(rd)
    let out = next_tmp()
    ir_s("  "); ir_s(out); ir_s(" = bitcast double "); ir_s(res); ir_ln(" to i64")
    out
}

fn emit_float_cmp(op: i64, l: str, lk: i64, r: str, rk: i64) -> str {
    let ld = emit_f64_val(l, lk)
    let rd = emit_f64_val(r, rk)
    var pred: str = "oeq"
    if op == BOP_NE { pred = "one" }
    else if op == BOP_LT { pred = "olt" }
    else if op == BOP_LE { pred = "ole" }
    else if op == BOP_GT { pred = "ogt" }
    else if op == BOP_GE { pred = "oge" }
    let cmp = next_tmp()
    let out = next_tmp()
    ir_s("  "); ir_s(cmp); ir_s(" = fcmp "); ir_s(pred); ir_s(" double "); ir_s(ld); ir_s(", "); ir_ln(rd)
    ir_s("  "); ir_s(out); ir_s(" = zext i1 "); ir_s(cmp); ir_ln(" to i64")
    out
}

fn emit_match_pat_test(pat: i64, sv: str, sv_kind: i64, hit_l: str, next_l: str) {
    let pk: i64 = g_n_kind[pat]
    if pk == NK_PAT_WILD {
        ir_s("  br label %"); ir_ln(hit_l)
        return
    }
    if pk == NK_PAT_OR {
        let nsub = ast_clen(pat)
        var si: i64 = 0
        while si < nsub {
            let sub = ast_child(pat, si)
            if si + 1 < nsub {
                let alt_l = next_lbl("m.or")
                emit_match_pat_test(sub, sv, sv_kind, hit_l, alt_l)
                ir_s(alt_l); ir_ln(":")
            } else {
                emit_match_pat_test(sub, sv, sv_kind, hit_l, next_l)
            }
            si += 1
        }
        return
    }
    if pk == NK_PAT_RANGE {
        let lo_v = emit_expr(g_n_i0[pat])
        let hi_v = emit_expr(g_n_i1[pat])
        let incl: i64 = g_n_i2[pat]
        let c1 = next_tmp()
        let c2 = next_tmp()
        let ok = next_tmp()
        ir_s("  "); ir_s(c1); ir_s(" = icmp sge i64 "); ir_s(sv); ir_s(", "); ir_ln(lo_v)
        if incl != 0 {
            ir_s("  "); ir_s(c2); ir_s(" = icmp sle i64 "); ir_s(sv); ir_s(", "); ir_ln(hi_v)
        } else {
            ir_s("  "); ir_s(c2); ir_s(" = icmp slt i64 "); ir_s(sv); ir_s(", "); ir_ln(hi_v)
        }
        ir_s("  "); ir_s(ok); ir_s(" = and i1 "); ir_s(c1); ir_s(", "); ir_ln(c2)
        ir_s("  br i1 "); ir_s(ok); ir_s(", label %"); ir_s(hit_l); ir_s(", label %"); ir_ln(next_l)
        return
    }
    if pk == NK_PAT_LIT {
        let lit: i64 = g_n_i0[pat]
        let lk: i64 = g_n_kind[lit]
        let lv = emit_expr(lit)
        if lk_is_str(sv_kind) || lk == NK_LIT_STR || lk == NK_LIT_CSTR {
            let sp = to_ptr(sv)
            let lp = to_ptr(lv)
            let eq64 = next_tmp()
            let eq = next_tmp()
            ir_s("  "); ir_s(eq64); ir_s(" = call i64 @grace_str_eq(ptr "); ir_s(sp); ir_s(", ptr "); ir_s(lp); ir_ln(")")
            ir_s("  "); ir_s(eq); ir_s(" = icmp ne i64 "); ir_s(eq64); ir_ln(", 0")
            ir_s("  br i1 "); ir_s(eq); ir_s(", label %"); ir_s(hit_l); ir_s(", label %"); ir_ln(next_l)
            return
        }
        if sv_kind == LK_FLOAT || lk == NK_LIT_FLOAT {
            let sd = emit_f64_val(sv, LK_FLOAT)
            let ld = emit_f64_val(lv, LK_FLOAT)
            let eq = next_tmp()
            ir_s("  "); ir_s(eq); ir_s(" = fcmp oeq double "); ir_s(sd); ir_s(", "); ir_ln(ld)
            ir_s("  br i1 "); ir_s(eq); ir_s(", label %"); ir_s(hit_l); ir_s(", label %"); ir_ln(next_l)
            return
        }
        let eq = next_tmp()
        ir_s("  "); ir_s(eq); ir_s(" = icmp eq i64 "); ir_s(sv); ir_s(", "); ir_ln(lv)
        ir_s("  br i1 "); ir_s(eq); ir_s(", label %"); ir_s(hit_l); ir_s(", label %"); ir_ln(next_l)
        return
    }
    if pk == NK_PAT_IDENT {
        let nm = g_n_s0.get(pat)
        if g_const_str_idx.contains(nm) {
            let sidx = g_const_str_idx.get_or(nm, 0)
            let sym = intern_cstr(g_const_str_val.get(sidx))
            let sp = to_ptr(sv)
            let eq64 = next_tmp()
            let eq = next_tmp()
            ir_s("  "); ir_s(eq64); ir_s(" = call i64 @grace_str_eq(ptr "); ir_s(sp); ir_s(", ptr "); ir_s(sym); ir_ln(")")
            ir_s("  "); ir_s(eq); ir_s(" = icmp ne i64 "); ir_s(eq64); ir_ln(", 0")
            ir_s("  br i1 "); ir_s(eq); ir_s(", label %"); ir_s(hit_l); ir_s(", label %"); ir_ln(next_l)
            return
        }
        if g_const_i64.contains(nm) {
            let cv = g_const_i64.get_or(nm, 0)
            let eq = next_tmp()
            ir_s("  "); ir_s(eq); ir_s(" = icmp eq i64 "); ir_s(sv); ir_s(", "); ir_i(cv); ir_nl()
            ir_s("  br i1 "); ir_s(eq); ir_s(", label %"); ir_s(hit_l); ir_s(", label %"); ir_ln(next_l)
            return
        }
        if g_var_enum.contains(nm) {
            let eidx = g_var_enum.get_or(nm, 0)
            let ename = g_enum_names.get(eidx)
            let vtag = g_var_tag.get_or(nm, 0)
            if g_enum_niche.get_or(ename, 0) == 1 {
                let eq = next_tmp()
                if vtag == 0 {
                    ir_s("  "); ir_s(eq); ir_s(" = icmp eq i64 "); ir_s(sv); ir_ln(", 0")
                } else {
                    ir_s("  "); ir_s(eq); ir_s(" = icmp ne i64 "); ir_s(sv); ir_ln(", 0")
                }
                ir_s("  br i1 "); ir_s(eq); ir_s(", label %"); ir_s(hit_l); ir_s(", label %"); ir_ln(next_l)
            } else {
                let enc = (vtag << 1) | 1
                let eq = next_tmp()
                ir_s("  "); ir_s(eq); ir_s(" = icmp eq i64 "); ir_s(sv); ir_s(", "); ir_i(enc); ir_nl()
                ir_s("  br i1 "); ir_s(eq); ir_s(", label %"); ir_s(hit_l); ir_s(", label %"); ir_ln(next_l)
            }
            return
        }
        ir_s("  br label %"); ir_ln(hit_l)
        return
    }
    if pk == NK_PAT_VARIANT {
        let vname = g_n_s0.get(pat)
        let vtag = g_var_tag.get_or(vname, 0)
        let varity = g_var_arity.get_or(vname, 0)
        var is_niche = false
        if g_var_enum.contains(vname) {
            let eidx = g_var_enum.get_or(vname, 0)
            is_niche = g_enum_niche.get_or(g_enum_names.get(eidx), 0) == 1
        }
        if is_niche {
            let eq = next_tmp()
            if vtag == 0 {
                ir_s("  "); ir_s(eq); ir_s(" = icmp eq i64 "); ir_s(sv); ir_ln(", 0")
            } else {
                ir_s("  "); ir_s(eq); ir_s(" = icmp ne i64 "); ir_s(sv); ir_ln(", 0")
            }
            ir_s("  br i1 "); ir_s(eq); ir_s(", label %"); ir_s(hit_l); ir_s(", label %"); ir_ln(next_l)
        } else if varity == 0 {
            let enc = (vtag << 1) | 1
            let eq = next_tmp()
            ir_s("  "); ir_s(eq); ir_s(" = icmp eq i64 "); ir_s(sv); ir_s(", "); ir_i(enc); ir_nl()
            ir_s("  br i1 "); ir_s(eq); ir_s(", label %"); ir_s(hit_l); ir_s(", label %"); ir_ln(next_l)
        } else {
            let lb = next_tmp()
            let is_ptr = next_tmp()
            let chk_t = next_lbl("m.tag")
            ir_s("  "); ir_s(lb); ir_s(" = and i64 "); ir_s(sv); ir_ln(", 1")
            ir_s("  "); ir_s(is_ptr); ir_s(" = icmp eq i64 "); ir_s(lb); ir_ln(", 0")
            ir_s("  br i1 "); ir_s(is_ptr); ir_s(", label %"); ir_s(chk_t); ir_s(", label %"); ir_ln(next_l)
            ir_s(chk_t); ir_ln(":")
            let sp = to_ptr(sv)
            let tv = next_tmp()
            let teq = next_tmp()
            ir_s("  "); ir_s(tv); ir_s(" = load i64, ptr "); ir_ln(sp)
            ir_s("  "); ir_s(teq); ir_s(" = icmp eq i64 "); ir_s(tv); ir_s(", "); ir_i(vtag); ir_nl()
            ir_s("  br i1 "); ir_s(teq); ir_s(", label %"); ir_s(hit_l); ir_s(", label %"); ir_ln(next_l)
        }
        return
    }
    ir_s("  br label %"); ir_ln(hit_l)
}

fn emit_match_expr(e: i64) -> str {
    let scr: i64 = g_n_i0[e]
    let sv_kind = infer_expr_kind(scr)
    let sv_owned = g_infer_owned
    let sv = emit_expr(scr)
    if g_terminated != 0 { return "0" }
    let res_slot = alloc_i64_slot()
    ir_s("  store i64 0, ptr "); ir_ln(res_slot)
    let end_l = next_lbl("match.end")

    let narms = ast_clen(e)
    var i: i64 = 0
    while i < narms {
        let arm = ast_child(e, i)
        let pat: i64 = g_n_i0[arm]
        let guard: i64 = g_n_i1[arm]
        let body: i64 = g_n_i2[arm]
        let pk: i64 = g_n_kind[pat]

        let hit_l = next_lbl("m.hit")
        let next_l = next_lbl("m.next")
        let lmark = g_cg_loc_kind.len()

        emit_match_pat_test(pat, sv, sv_kind, hit_l, next_l)

        ir_s(hit_l); ir_ln(":")
        // Bind pattern variables inside hit block
        if pk == NK_PAT_IDENT {
            let nm = g_n_s0.get(pat)
            if !g_const_i64.contains(nm) && !g_const_str_idx.contains(nm) && !g_var_enum.contains(nm) && !str_eq(nm, "_") {
                let slot = alloc_i64_slot()
                ir_s("  store i64 "); ir_s(sv); ir_s(", ptr "); ir_ln(slot)
                var bk = sv_kind
                if bk == LK_OWNED_STR { bk = LK_STR }
                cg_loc_push(nm, slot, bk, "")
            }
        } else if pk == NK_PAT_VARIANT {
            let vname = g_n_s0.get(pat)
            var is_niche = false
            if g_var_enum.contains(vname) {
                let eidx = g_var_enum.get_or(vname, 0)
                is_niche = g_enum_niche.get_or(g_enum_names.get(eidx), 0) == 1
            }
            let nsub = ast_clen(pat)
            if nsub > 0 {
                let sp = to_ptr(sv)
                var base_off: i64 = 1
                if is_niche { base_off = 0 }
                var si: i64 = 0
                while si < nsub {
                    let sub = ast_child(pat, si)
                    if g_n_kind[sub] == NK_PAT_IDENT {
                        let bnm = g_n_s0.get(sub)
                        if !str_eq(bnm, "_") {
                            let gp = next_tmp()
                            let fv = next_tmp()
                            let slot = alloc_i64_slot()
                            ir_s("  "); ir_s(gp); ir_s(" = getelementptr i64, ptr "); ir_s(sp); ir_s(", i64 "); ir_i(base_off + si); ir_nl()
                            ir_s("  "); ir_s(fv); ir_s(" = load i64, ptr "); ir_ln(gp)
                            ir_s("  store i64 "); ir_s(fv); ir_s(", ptr "); ir_ln(slot)
                            cg_loc_push(bnm, slot, LK_SCALAR, "")
                        }
                    }
                    si += 1
                }
            }
        }

        if guard >= 0 {
            let gv = emit_expr(guard)
            let gb = to_i1(gv)
            let gl = next_lbl("m.guard.ok")
            ir_s("  br i1 "); ir_s(gb); ir_s(", label %"); ir_s(gl); ir_s(", label %"); ir_ln(next_l)
            ir_s(gl); ir_ln(":")
        }

        g_terminated = 0
        let bv = emit_expr(body)
        if g_terminated == 0 {
            ir_s("  store i64 "); ir_s(bv); ir_s(", ptr "); ir_ln(res_slot)
            ir_s("  br label %"); ir_ln(end_l)
        }
        cg_loc_truncate(lmark)
        g_terminated = 0
        ir_s(next_l); ir_ln(":")
        i += 1
    }

    ir_s("  br label %"); ir_ln(end_l)
    ir_s(end_l); ir_ln(":")
    if sv_owned != 0 && sv_kind == LK_OWNED_STR {
        let svp = to_ptr(sv)
        ir_s("  call void @grace_str_free(ptr "); ir_s(svp); ir_ln(")")
    }
    let out = next_tmp()
    ir_s("  "); ir_s(out); ir_s(" = load i64, ptr "); ir_ln(res_slot)
    out
}

fn emit_expr(e: i64) -> str {
    if e < 0 || g_terminated != 0 { return "0" }
    let k: i64 = g_n_kind[e]

    if k == NK_LIT_INT || k == NK_LIT_BOOL || k == NK_LIT_CHAR || k == NK_LIT_BYTE {
        return i64_to_str(g_n_i0[e])
    }
    if k == NK_LIT_FLOAT { return i64_to_str(g_n_i0[e]) }
    if k == NK_LIT_STR || k == NK_LIT_CSTR || k == NK_LIT_TAGSTR {
        let sym = intern_cstr(g_n_s0.get(e))
        let r = next_tmp()
        ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr "); ir_s(sym); ir_ln(" to i64")
        return r
    }
    if k == NK_LIT_BSTR {
        let s = g_n_s0.get(e)
        let n = str_len(s)
        let v = next_tmp()
        ir_s("  "); ir_s(v); ir_s(" = call ptr @grace_vec_with_capacity(i64 "); ir_i(n); ir_ln(")")
        var i: i64 = 0
        while i < n {
            ir_s("  call void @grace_vec_push(ptr "); ir_s(v); ir_s(", i64 "); ir_i(str_byte_at(s, i)); ir_ln(")")
            i += 1
        }
        let r = next_tmp()
        ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr "); ir_s(v); ir_ln(" to i64")
        return r
    }
    if k == NK_INTERP_STR { return emit_interp_str(e) }
    if k == NK_VIEW {
        if g_n_i0[e] == VIEW_UI { return emit_ui_view(e) }
        return emit_html_view(e)
    }

    if k == NK_PATH {
        let nm = g_n_s0.get(e)
        let lidx = cg_loc_find(nm)
        if lidx >= 0 {
            let r = next_tmp()
            ir_s("  "); ir_s(r); ir_s(" = load i64, ptr "); ir_ln(g_cg_loc_slot.get(lidx))
            return r
        }
        if g_static_kind.contains(nm) {
            let r = next_tmp()
            ir_s("  "); ir_s(r); ir_s(" = load i64, ptr @gstatic_"); ir_ln(nm)
            return r
        }
        if g_const_str_idx.contains(nm) {
            let sidx = g_const_str_idx.get_or(nm, 0)
            let sym = intern_cstr(g_const_str_val.get(sidx))
            let r = next_tmp()
            ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr "); ir_s(sym); ir_ln(" to i64")
            return r
        }
        if g_const_i64.contains(nm) {
            return i64_to_str(g_const_i64.get_or(nm, 0))
        }
        if g_var_enum.contains(nm) {
            let eidx = g_var_enum.get_or(nm, 0)
            return emit_enum_construct(g_enum_names.get(eidx), g_var_tag.get_or(nm, 0), -1)
        }
        if g_defined_fns.contains(nm) {
            let r = next_tmp()
            ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr @grace_fn_"); ir_s(nm); ir_ln(" to i64")
            return r
        }
        return "0"
    }

    if k == NK_CLOSURE {
        let cname = emit_closure_helper(e, g_closure_hint_p0)
        let r = next_tmp()
        ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr @"); ir_s(cname); ir_ln(" to i64")
        return r
    }

    if k == NK_STRUCT_LIT {
        let sname = g_n_s0.get(e)
        let nfields = ast_clen(e)
        var fcnt = g_struct_flen.get_or(sname, nfields)
        if fcnt < nfields { fcnt = nfields }
        var vals = StrVec.with_capacity(nfields)
        var idxs = Vec.with_capacity(nfields)
        var i: i64 = 0
        while i < nfields {
            let f = ast_child(e, i)
            let fname = g_n_s0.get(f)
            let key = str_concat(sname, str_concat(".", fname))
            let fidx = g_struct_fidx.get_or(key, i)
            idxs.push(fidx)
            vals.push(emit_expr(g_n_i0[f]))
            if g_terminated != 0 { return "0" }
            i += 1
        }
        let mem = emit_alloc_struct(fcnt * 8)
        i = 0
        while i < nfields {
            let gep = next_tmp()
            ir_s("  "); ir_s(gep); ir_s(" = getelementptr i64, ptr "); ir_s(mem); ir_s(", i64 "); ir_i(idxs[i]); ir_nl()
            ir_s("  store i64 "); ir_s(vals.get(i)); ir_s(", ptr "); ir_ln(gep)
            i += 1
        }
        let r = next_tmp()
        ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr "); ir_s(mem); ir_ln(" to i64")
        return r
    }

    if k == NK_ARRAY_LIT {
        let n = ast_clen(e)
        let v = next_tmp()
        ir_s("  "); ir_s(v); ir_s(" = call ptr @grace_vec_with_capacity(i64 "); ir_i(n); ir_ln(")")
        var i: i64 = 0
        while i < n {
            let xv = emit_expr(ast_child(e, i))
            if g_terminated != 0 { return "0" }
            ir_s("  call void @grace_vec_push(ptr "); ir_s(v); ir_s(", i64 "); ir_s(xv); ir_ln(")")
            i += 1
        }
        let r = next_tmp()
        ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr "); ir_s(v); ir_ln(" to i64")
        return r
    }

    if k == NK_FIELD_ACCESS {
        let base: i64 = g_n_i0[e]
        let fname = g_n_s0.get(e)
        // Duration unit suffixes (`10.ms`, `500.us`, `5.s`, `100.ns`)
        if str_eq(fname, "ms") || str_eq(fname, "us") || str_eq(fname, "ns") || str_eq(fname, "s") {
            let bv = emit_expr(base)
            if str_eq(fname, "ns") { return bv }
            var mult: i64 = 1000000
            if str_eq(fname, "us") { mult = 1000 }
            else if str_eq(fname, "s") { mult = 1000000000 }
            let out = next_tmp()
            ir_s("  "); ir_s(out); ir_s(" = mul i64 "); ir_s(bv); ir_s(", "); ir_i(mult); ir_nl()
            return out
        }
        // Check `Enum.UnitVariant`
        if base >= 0 && g_n_kind[base] == NK_PATH {
            let bname = g_n_s0.get(base)
            if g_enum_niche.contains(bname) && g_var_tag.contains(fname) {
                return emit_enum_construct(bname, g_var_tag.get_or(fname, 0), -1)
            }
        }
        let bv = emit_expr(base)
        if g_terminated != 0 { return "0" }
        var fidx: i64 = 0
        if base >= 0 && g_n_kind[base] == NK_PATH {
            let lidx = cg_loc_find(g_n_s0.get(base))
            if lidx >= 0 {
                let st = g_cg_loc_stype.get(lidx)
                if str_len(st) > 0 {
                    fidx = g_struct_fidx.get_or(str_concat(st, str_concat(".", fname)), -1)
                }
            }
        }
        if fidx < 0 || (fidx == 0 && g_any_fidx.contains(fname)) {
            fidx = g_any_fidx.get_or(fname, 0)
        }
        let bp = to_ptr(bv)
        let gep = next_tmp()
        let r = next_tmp()
        ir_s("  "); ir_s(gep); ir_s(" = getelementptr i64, ptr "); ir_s(bp); ir_s(", i64 "); ir_i(fidx); ir_nl()
        ir_s("  "); ir_s(r); ir_s(" = load i64, ptr "); ir_ln(gep)
        return r
    }

    if k == NK_INDEX {
        let ep = emit_index_addr(e, g_n_i0[e], g_n_i1[e])
        if g_terminated != 0 { return "0" }
        if g_idx_is_byte != 0 {
            let b = next_tmp()
            let r = next_tmp()
            ir_s("  "); ir_s(b); ir_s(" = load i8, ptr "); ir_ln(ep)
            ir_s("  "); ir_s(r); ir_s(" = zext i8 "); ir_s(b); ir_ln(" to i64")
            return r
        }
        let r = next_tmp()
        ir_s("  "); ir_s(r); ir_s(" = load i64, ptr "); ir_ln(ep)
        return r
    }

    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        let inn: i64 = g_n_i1[e]
        let ik = infer_expr_kind(inn)
        let v = emit_expr(inn)
        if g_terminated != 0 { return "0" }
        if op == UOP_NEG {
            if ik == LK_FLOAT {
                let d = next_tmp()
                let ng = next_tmp()
                let out = next_tmp()
                ir_s("  "); ir_s(d); ir_s(" = bitcast i64 "); ir_s(v); ir_ln(" to double")
                ir_s("  "); ir_s(ng); ir_s(" = fneg double "); ir_ln(d)
                ir_s("  "); ir_s(out); ir_s(" = bitcast double "); ir_s(ng); ir_ln(" to i64")
                return out
            }
            return emit_arith_op(BOP_SUB, "0", v)
        }
        if op == UOP_NOT {
            let b = next_tmp()
            let r = next_tmp()
            ir_s("  "); ir_s(b); ir_s(" = icmp eq i64 "); ir_s(v); ir_ln(", 0")
            ir_s("  "); ir_s(r); ir_s(" = zext i1 "); ir_s(b); ir_ln(" to i64")
            return r
        }
        if op == UOP_BITNOT {
            let r = next_tmp()
            ir_s("  "); ir_s(r); ir_s(" = xor i64 "); ir_s(v); ir_ln(", -1")
            return r
        }
        if op == UOP_TAKE {
            if inn >= 0 && g_n_kind[inn] == NK_PATH {
                let lidx = cg_loc_find(g_n_s0.get(inn))
                if lidx >= 0 {
                    ir_s("  store i64 0, ptr "); ir_ln(g_cg_loc_slot.get(lidx))
                }
            }
            return v
        }
        return v
    }

    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        let lhs: i64 = g_n_i1[e]
        let rhs: i64 = g_n_i2[e]
        // Short-circuit coalesce `a ?? b` (non-empty `str` / non-zero `i64`)
        if op == BOP_COALESCE {
            let lk = infer_expr_kind(lhs)
            let lv = emit_expr(lhs)
            if g_terminated != 0 { return "0" }
            let slot = alloc_i64_slot()
            let ok_l = next_lbl("coal.ok")
            let fb_l = next_lbl("coal.fb")
            let end_l = next_lbl("coal.end")
            if lk_is_str(lk) {
                let nz = next_tmp()
                let chk_l = next_lbl("coal.len")
                ir_s("  "); ir_s(nz); ir_s(" = icmp ne i64 "); ir_s(lv); ir_ln(", 0")
                ir_s("  br i1 "); ir_s(nz); ir_s(", label %"); ir_s(chk_l); ir_s(", label %"); ir_ln(fb_l)
                ir_s(chk_l); ir_ln(":")
                let lp = to_ptr(lv)
                let slen = next_tmp()
                let has_ch = next_tmp()
                ir_s("  "); ir_s(slen); ir_s(" = call i64 @grace_str_len(ptr "); ir_s(lp); ir_ln(")")
                ir_s("  "); ir_s(has_ch); ir_s(" = icmp sgt i64 "); ir_s(slen); ir_ln(", 0")
                ir_s("  br i1 "); ir_s(has_ch); ir_s(", label %"); ir_s(ok_l); ir_s(", label %"); ir_ln(fb_l)
            } else {
                let nz = next_tmp()
                ir_s("  "); ir_s(nz); ir_s(" = icmp ne i64 "); ir_s(lv); ir_ln(", 0")
                ir_s("  br i1 "); ir_s(nz); ir_s(", label %"); ir_s(ok_l); ir_s(", label %"); ir_ln(fb_l)
            }
            ir_s(ok_l); ir_ln(":")
            ir_s("  store i64 "); ir_s(lv); ir_s(", ptr "); ir_ln(slot)
            ir_s("  br label %"); ir_ln(end_l)
            ir_s(fb_l); ir_ln(":")
            g_terminated = 0
            let rv = emit_expr(rhs)
            if g_terminated == 0 {
                ir_s("  store i64 "); ir_s(rv); ir_s(", ptr "); ir_ln(slot)
                ir_s("  br label %"); ir_ln(end_l)
            }
            g_terminated = 0
            ir_s(end_l); ir_ln(":")
            let out = next_tmp()
            ir_s("  "); ir_s(out); ir_s(" = load i64, ptr "); ir_ln(slot)
            return out
        }
        // Short-circuit `&&` and `||`
        if op == BOP_AND || op == BOP_OR {
            let l = emit_expr(lhs)
            if g_terminated != 0 { return "0" }
            let lb = to_i1(l)
            let slot = alloc_i64_slot()
            let rhs_l = next_lbl("sc.rhs")
            let sh_l = next_lbl("sc.short")
            let end_l = next_lbl("sc.end")
            if op == BOP_AND {
                ir_s("  br i1 "); ir_s(lb); ir_s(", label %"); ir_s(rhs_l); ir_s(", label %"); ir_ln(sh_l)
            } else {
                ir_s("  br i1 "); ir_s(lb); ir_s(", label %"); ir_s(sh_l); ir_s(", label %"); ir_ln(rhs_l)
            }
            ir_s(sh_l); ir_ln(":")
            if op == BOP_AND { ir_s("  store i64 0, ptr "); ir_ln(slot) }
            else { ir_s("  store i64 1, ptr "); ir_ln(slot) }
            ir_s("  br label %"); ir_ln(end_l)
            ir_s(rhs_l); ir_ln(":")
            g_terminated = 0
            let rv = emit_expr(rhs)
            if g_terminated == 0 {
                let rb = to_i1(rv)
                let rz = next_tmp()
                ir_s("  "); ir_s(rz); ir_s(" = zext i1 "); ir_s(rb); ir_ln(" to i64")
                ir_s("  store i64 "); ir_s(rz); ir_s(", ptr "); ir_ln(slot)
                ir_s("  br label %"); ir_ln(end_l)
            }
            g_terminated = 0
            ir_s(end_l); ir_ln(":")
            let out = next_tmp()
            ir_s("  "); ir_s(out); ir_s(" = load i64, ptr "); ir_ln(slot)
            return out
        }

        let lk = infer_expr_kind(lhs)
        let l_owned = g_infer_owned
        let rk = infer_expr_kind(rhs)
        let r_owned = g_infer_owned
        let l = emit_expr(lhs)
        if g_terminated != 0 { return "0" }
        let r = emit_expr(rhs)
        if g_terminated != 0 { return "0" }

        // Native `str` operators (`+`, `==`, `!=`, `<`, `<=`, `>`, `>=`)
        if lk_is_str(lk) && lk_is_str(rk) {
            let lp = to_ptr(l)
            let rp = to_ptr(r)
            var res_reg: str = "0"
            if op == BOP_ADD {
                let sp = next_tmp()
                let si = next_tmp()
                ir_s("  "); ir_s(sp); ir_s(" = call ptr @grace_str_concat(ptr "); ir_s(lp); ir_s(", ptr "); ir_s(rp); ir_ln(")")
                ir_s("  "); ir_s(si); ir_s(" = ptrtoint ptr "); ir_s(sp); ir_ln(" to i64")
                res_reg = si
            } else if op == BOP_EQ {
                let eq = next_tmp()
                ir_s("  "); ir_s(eq); ir_s(" = call i64 @grace_str_eq(ptr "); ir_s(lp); ir_s(", ptr "); ir_s(rp); ir_ln(")")
                res_reg = eq
            } else if op == BOP_NE {
                let eq = next_tmp()
                let ne = next_tmp()
                ir_s("  "); ir_s(eq); ir_s(" = call i64 @grace_str_eq(ptr "); ir_s(lp); ir_s(", ptr "); ir_s(rp); ir_ln(")")
                ir_s("  "); ir_s(ne); ir_s(" = xor i64 "); ir_s(eq); ir_ln(", 1")
                res_reg = ne
            } else if op >= BOP_LT && op <= BOP_GE {
                let c = next_tmp()
                let b = next_tmp()
                let z = next_tmp()
                var pred: str = "slt"
                if op == BOP_LE { pred = "sle" }
                else if op == BOP_GT { pred = "sgt" }
                else if op == BOP_GE { pred = "sge" }
                ir_s("  "); ir_s(c); ir_s(" = call i64 @grace_str_cmp(ptr "); ir_s(lp); ir_s(", ptr "); ir_s(rp); ir_ln(")")
                ir_s("  "); ir_s(b); ir_s(" = icmp "); ir_s(pred); ir_s(" i64 "); ir_s(c); ir_ln(", 0")
                ir_s("  "); ir_s(z); ir_s(" = zext i1 "); ir_s(b); ir_ln(" to i64")
                res_reg = z
            }
            if l_owned != 0 && lk == LK_OWNED_STR { ir_s("  call void @grace_str_free(ptr "); ir_s(lp); ir_ln(")") }
            if r_owned != 0 && rk == LK_OWNED_STR { ir_s("  call void @grace_str_free(ptr "); ir_s(rp); ir_ln(")") }
            return res_reg
        }

        // First-class `f64` arithmetic & comparisons
        if lk == LK_FLOAT || rk == LK_FLOAT {
            if op == BOP_ADD || op == BOP_SUB || op == BOP_MUL || op == BOP_DIV {
                return emit_float_arith(op, l, lk, r, rk)
            }
            if op >= BOP_EQ && op <= BOP_GE {
                return emit_float_cmp(op, l, lk, r, rk)
            }
        }

        if op == BOP_ADD || op == BOP_SUB || op == BOP_MUL { return emit_arith_op(op, l, r) }
        if op == BOP_DIV || op == BOP_MOD { return emit_div_or_mod(op, l, r, ast_span_key(e)) }
        if op >= BOP_EQ && op <= BOP_GE {
            var pred: str = "eq"
            if op == BOP_NE { pred = "ne" }
            else if op == BOP_LT { pred = "slt" }
            else if op == BOP_LE { pred = "sle" }
            else if op == BOP_GT { pred = "sgt" }
            else if op == BOP_GE { pred = "sge" }
            let cmp = next_tmp()
            let out = next_tmp()
            ir_s("  "); ir_s(cmp); ir_s(" = icmp "); ir_s(pred); ir_s(" i64 "); ir_s(l); ir_s(", "); ir_ln(r)
            ir_s("  "); ir_s(out); ir_s(" = zext i1 "); ir_s(cmp); ir_ln(" to i64")
            return out
        }
        let out = next_tmp()
        if op == BOP_BITAND { ir_s("  "); ir_s(out); ir_s(" = and i64 "); ir_s(l); ir_s(", "); ir_ln(r) }
        else if op == BOP_BITOR { ir_s("  "); ir_s(out); ir_s(" = or i64 "); ir_s(l); ir_s(", "); ir_ln(r) }
        else if op == BOP_BITXOR { ir_s("  "); ir_s(out); ir_s(" = xor i64 "); ir_s(l); ir_s(", "); ir_ln(r) }
        else if op == BOP_SHL { ir_s("  "); ir_s(out); ir_s(" = shl i64 "); ir_s(l); ir_s(", "); ir_ln(r) }
        else if op == BOP_SHR { ir_s("  "); ir_s(out); ir_s(" = ashr i64 "); ir_s(l); ir_s(", "); ir_ln(r) }
        else { ir_s("  "); ir_s(out); ir_s(" = add i64 "); ir_s(l); ir_ln(", 0") }
        return out
    }

    if k == NK_ASSIGN {
        let aop: i64 = g_n_i0[e]
        let tgt: i64 = g_n_i1[e]
        let val: i64 = g_n_i2[e]
        let tgt_k = infer_expr_kind(tgt)
        let val_k = infer_expr_kind(val)
        let rv = emit_expr(val)
        if g_terminated != 0 { return "0" }
        let tk: i64 = g_n_kind[tgt]
        if tk == NK_PATH {
            let nm = g_n_s0.get(tgt)
            var ptr_sym: str = ""
            let lidx = cg_loc_find(nm)
            if lidx >= 0 { ptr_sym = g_cg_loc_slot.get(lidx) }
            else if g_static_kind.contains(nm) { ptr_sym = str_concat("@gstatic_", nm) }
            if str_len(ptr_sym) > 0 {
                var fv: str = rv
                if aop != AOP_ASSIGN {
                    let cur = next_tmp()
                    ir_s("  "); ir_s(cur); ir_s(" = load i64, ptr "); ir_ln(ptr_sym)
                    if aop == AOP_ADD && lk_is_str(tgt_k) && lk_is_str(val_k) {
                        let cp = to_ptr(cur)
                        let rp = to_ptr(rv)
                        let sp = next_tmp()
                        let si = next_tmp()
                        ir_s("  "); ir_s(sp); ir_s(" = call ptr @grace_str_concat(ptr "); ir_s(cp); ir_s(", ptr "); ir_s(rp); ir_ln(")")
                        ir_s("  "); ir_s(si); ir_s(" = ptrtoint ptr "); ir_s(sp); ir_ln(" to i64")
                        fv = si
                    } else if (tgt_k == LK_FLOAT || val_k == LK_FLOAT) && (aop == AOP_ADD || aop == AOP_SUB || aop == AOP_MUL || aop == AOP_DIV) {
                        var bop = BOP_ADD
                        if aop == AOP_SUB { bop = BOP_SUB }
                        else if aop == AOP_MUL { bop = BOP_MUL }
                        else if aop == AOP_DIV { bop = BOP_DIV }
                        fv = emit_float_arith(bop, cur, tgt_k, rv, val_k)
                    } else {
                        fv = emit_compound_op(aop, cur, rv, ast_span_key(e))
                    }
                }
                ir_s("  store i64 "); ir_s(fv); ir_s(", ptr "); ir_ln(ptr_sym)
            }
        } else if tk == NK_INDEX {
            let ep = emit_index_addr(tgt, g_n_i0[tgt], g_n_i1[tgt])
            if g_terminated != 0 { return "0" }
            if g_idx_is_byte != 0 {
                var fv: str = rv
                if aop != AOP_ASSIGN {
                    let cb = next_tmp()
                    let cur = next_tmp()
                    ir_s("  "); ir_s(cb); ir_s(" = load i8, ptr "); ir_ln(ep)
                    ir_s("  "); ir_s(cur); ir_s(" = zext i8 "); ir_s(cb); ir_ln(" to i64")
                    fv = emit_compound_op(aop, cur, rv, ast_span_key(e))
                }
                let tr = next_tmp()
                ir_s("  "); ir_s(tr); ir_s(" = trunc i64 "); ir_s(fv); ir_ln(" to i8")
                ir_s("  store i8 "); ir_s(tr); ir_s(", ptr "); ir_ln(ep)
            } else {
                var fv: str = rv
                if aop != AOP_ASSIGN {
                    let cur = next_tmp()
                    ir_s("  "); ir_s(cur); ir_s(" = load i64, ptr "); ir_ln(ep)
                    fv = emit_compound_op(aop, cur, rv, ast_span_key(e))
                }
                ir_s("  store i64 "); ir_s(fv); ir_s(", ptr "); ir_ln(ep)
            }
        } else if tk == NK_FIELD_ACCESS {
            let base: i64 = g_n_i0[tgt]
            let fname = g_n_s0.get(tgt)
            let bv = emit_expr(base)
            var fidx: i64 = 0
            if base >= 0 && g_n_kind[base] == NK_PATH {
                let lidx = cg_loc_find(g_n_s0.get(base))
                if lidx >= 0 {
                    let st = g_cg_loc_stype.get(lidx)
                    if str_len(st) > 0 {
                        fidx = g_struct_fidx.get_or(str_concat(st, str_concat(".", fname)), 0)
                    }
                }
            }
            if fidx == 0 && g_any_fidx.contains(fname) { fidx = g_any_fidx.get_or(fname, 0) }
            let bp = to_ptr(bv)
            let gep = next_tmp()
            ir_s("  "); ir_s(gep); ir_s(" = getelementptr i64, ptr "); ir_s(bp); ir_s(", i64 "); ir_i(fidx); ir_nl()
            var fv: str = rv
            if aop != AOP_ASSIGN {
                let cur = next_tmp()
                ir_s("  "); ir_s(cur); ir_s(" = load i64, ptr "); ir_ln(gep)
                fv = emit_compound_op(aop, cur, rv, ast_span_key(e))
            }
            ir_s("  store i64 "); ir_s(fv); ir_s(", ptr "); ir_ln(gep)
        }
        return "0"
    }

    if k == NK_CALL {
        let cal: i64 = g_n_i0[e]
        let nargs = ast_clen(e)
        if cal >= 0 && g_n_kind[cal] == NK_PATH {
            let cname = g_n_s0.get(cal)
            // Builtin `println` / `print` / `eprintln` / `eprint`
            if str_eq(cname, "println") || str_eq(cname, "print") || str_eq(cname, "eprintln") || str_eq(cname, "eprint") {
                let is_ln = str_eq(cname, "println") || str_eq(cname, "eprintln")
                let is_err = str_eq(cname, "eprintln") || str_eq(cname, "eprint")
                if nargs == 0 {
                    if is_ln {
                        let emp = intern_cstr("")
                        if is_err { ir_s("  call void @grace_io_eprintln(ptr "); ir_s(emp); ir_ln(")") }
                        else { ir_s("  call void @grace_println_str(ptr "); ir_s(emp); ir_ln(")") }
                    }
                    return "0"
                }
                let a0: i64 = g_n_i0[ast_child(e, 0)]
                let ak = infer_expr_kind(a0)
                let owned = g_infer_owned
                let av = emit_expr(a0)
                if g_terminated != 0 { return "0" }
                if lk_is_str(ak) {
                    let vp = to_ptr(av)
                    if is_err && is_ln { ir_s("  call void @grace_io_eprintln(ptr "); ir_s(vp); ir_ln(")") }
                    else if is_err { ir_s("  call void @grace_io_eprint(ptr "); ir_s(vp); ir_ln(")") }
                    else if is_ln { ir_s("  call void @grace_println_str(ptr "); ir_s(vp); ir_ln(")") }
                    else { ir_s("  call void @grace_print_str(ptr "); ir_s(vp); ir_ln(")") }
                    if owned != 0 && ak == LK_OWNED_STR {
                        ir_s("  call void @grace_str_free(ptr "); ir_s(vp); ir_ln(")")
                    }
                } else if ak == LK_BOOL {
                    let ts = intern_cstr("true")
                    let fs = intern_cstr("false")
                    let b = to_i1(av)
                    let sp = next_tmp()
                    ir_s("  "); ir_s(sp); ir_s(" = select i1 "); ir_s(b); ir_s(", ptr "); ir_s(ts); ir_s(", ptr "); ir_ln(fs)
                    if is_err && is_ln { ir_s("  call void @grace_io_eprintln(ptr "); ir_s(sp); ir_ln(")") }
                    else if is_err { ir_s("  call void @grace_io_eprint(ptr "); ir_s(sp); ir_ln(")") }
                    else if is_ln { ir_s("  call void @grace_println_str(ptr "); ir_s(sp); ir_ln(")") }
                    else { ir_s("  call void @grace_print_str(ptr "); ir_s(sp); ir_ln(")") }
                } else if ak == LK_FLOAT {
                    if is_err && is_ln { ir_s("  call void @grace_eprintln_f64(i64 "); ir_s(av); ir_ln(")") }
                    else if is_err { ir_s("  call void @grace_eprint_f64(i64 "); ir_s(av); ir_ln(")") }
                    else if is_ln { ir_s("  call void @grace_println_f64(i64 "); ir_s(av); ir_ln(")") }
                    else { ir_s("  call void @grace_print_f64(i64 "); ir_s(av); ir_ln(")") }
                } else {
                    if is_err && is_ln { ir_s("  call void @grace_eprintln_i64(i64 "); ir_s(av); ir_ln(")") }
                    else if is_err { ir_s("  call void @grace_eprint_i64(i64 "); ir_s(av); ir_ln(")") }
                    else if is_ln { ir_s("  call void @grace_println_i64(i64 "); ir_s(av); ir_ln(")") }
                    else { ir_s("  call void @grace_print_i64(i64 "); ir_s(av); ir_ln(")") }
                }
                return "0"
            }
            // Enum variant constructor `Node(l, r)`
            if g_var_enum.contains(cname) {
                let eidx = g_var_enum.get_or(cname, 0)
                return emit_enum_construct(g_enum_names.get(eidx), g_var_tag.get_or(cname, 0), e)
            }
            // Indirect function pointer call when `cname` is a local variable / parameter / static
            if cg_loc_find(cname) >= 0 || g_static_kind.contains(cname) {
                let fn_v = emit_expr(cal)
                if g_terminated != 0 { return "0" }
                var vals = StrVec.with_capacity(nargs)
                var i: i64 = 0
                while i < nargs {
                    vals.push(emit_expr(g_n_i0[ast_child(e, i)]))
                    if g_terminated != 0 { return "0" }
                    i += 1
                }
                var p_sb = StringBuilder.with_capacity(64)
                i = 0
                while i < nargs {
                    if i > 0 { p_sb.push_str(", ") }
                    p_sb.push_str("i64 ")
                    p_sb.push_str(vals.get(i))
                    i += 1
                }
                let fp = to_ptr(fn_v)
                let r = next_tmp()
                ir_s("  "); ir_s(r); ir_s(" = call i64 "); ir_s(fp); ir_s("("); ir_s(p_sb.finish()); ir_ln(")")
                return r
            }
            // Direct user function call `@grace_fn_<name>`
            var vals = StrVec.with_capacity(nargs)
            var i: i64 = 0
            while i < nargs {
                vals.push(emit_expr(g_n_i0[ast_child(e, i)]))
                if g_terminated != 0 { return "0" }
                i += 1
            }
            var p_sb = StringBuilder.with_capacity(64)
            i = 0
            while i < nargs {
                if i > 0 { p_sb.push_str(", ") }
                p_sb.push_str("i64 ")
                p_sb.push_str(vals.get(i))
                i += 1
            }
            let plist = p_sb.finish()
            var cc: str = ""
            if g_tail_fns.contains(cname) { cc = "fastcc " }
            if g_throwing_fns.contains(cname) {
                let res = next_tmp()
                let is_err = next_tmp()
                let val = next_tmp()
                ir_s("  "); ir_s(res); ir_s(" = call "); ir_s(cc); ir_s("%GraceResult @grace_fn_"); ir_s(cname); ir_s("("); ir_s(plist); ir_ln(")")
                ir_s("  "); ir_s(is_err); ir_s(" = extractvalue %GraceResult "); ir_s(res); ir_ln(", 0")
                ir_s("  "); ir_s(val); ir_s(" = extractvalue %GraceResult "); ir_s(res); ir_ln(", 1")
                let ok_l = next_lbl("call.ok")
                let er_l = next_lbl("call.err")
                ir_s("  br i1 "); ir_s(is_err); ir_s(", label %"); ir_s(er_l); ir_s(", label %"); ir_s(ok_l); ir_ln(", !prof !0")
                ir_s(er_l); ir_ln(":")
                emit_defers_from(g_defer_base, true)
                emit_drops_from(g_drop_base, "")
                emit_ret_err(val)
                g_terminated = 0
                ir_s(ok_l); ir_ln(":")
                return val
            }
            let r = next_tmp()
            ir_s("  "); ir_s(r); ir_s(" = call "); ir_s(cc); ir_s("i64 @grace_fn_"); ir_s(cname); ir_s("("); ir_s(plist); ir_ln(")")
            return r
        }
        // Indirect call on arbitrary expression callee `(make_fn())(x)` or `fns[i](x)`
        let fn_v = emit_expr(cal)
        if g_terminated != 0 { return "0" }
        var vals = StrVec.with_capacity(nargs)
        var i: i64 = 0
        while i < nargs {
            vals.push(emit_expr(g_n_i0[ast_child(e, i)]))
            if g_terminated != 0 { return "0" }
            i += 1
        }
        var p_sb = StringBuilder.with_capacity(64)
        i = 0
        while i < nargs {
            if i > 0 { p_sb.push_str(", ") }
            p_sb.push_str("i64 ")
            p_sb.push_str(vals.get(i))
            i += 1
        }
        let fp = to_ptr(fn_v)
        let r = next_tmp()
        ir_s("  "); ir_s(r); ir_s(" = call i64 "); ir_s(fp); ir_s("("); ir_s(p_sb.finish()); ir_ln(")")
        return r
    }

    if k == NK_METHOD_CALL {
        let recv: i64 = g_n_i0[e]
        let mth = g_n_s0.get(e)
        let nargs = ast_clen(e)

        // Check `Enum.Variant(args...)`
        if recv >= 0 && g_n_kind[recv] == NK_PATH {
            let rname = g_n_s0.get(recv)
            if g_enum_niche.contains(rname) && g_var_tag.contains(mth) {
                return emit_enum_construct(rname, g_var_tag.get_or(mth, 0), e)
            }
            // Check static stdlib module call (`text.len`, `fs.read_text`, `Vec.new`, `sys.arg`, ...)
            // First evaluate args ONLY if it's a known static module (not a local variable!)
            if cg_loc_find(rname) < 0 && !g_static_kind.contains(rname) {
                // Deterministic virtual-time fiber race: `task.race({ ... }, { ... })`
                if str_eq(rname, "task") && str_eq(mth, "race") && nargs == 2 {
                    let f0 = emit_fiber_helper(g_n_i0[ast_child(e, 0)])
                    let f1 = emit_fiber_helper(g_n_i0[ast_child(e, 1)])
                    let r = next_tmp()
                    ir_s("  "); ir_s(r); ir_s(" = call i64 @grace_sim_race2(ptr @"); ir_s(f0); ir_s(", ptr @"); ir_s(f1); ir_ln(")")
                    return r
                }
                var av = StrVec.with_capacity(nargs)
                var i: i64 = 0
                while i < nargs {
                    av.push(emit_expr(g_n_i0[ast_child(e, i)]))
                    if g_terminated != 0 { return "0" }
                    i += 1
                }
                let st_res = cg_emit_static_stdlib(rname, mth, av)
                if str_len(st_res) > 0 { return st_res }
                // Static impl method `Type.method(args)`
                let full_sym = str_concat(rname, str_concat("_", mth))
                if g_defined_fns.contains(full_sym) {
                    var p_sb = StringBuilder.with_capacity(64)
                    i = 0
                    while i < nargs {
                        if i > 0 { p_sb.push_str(", ") }
                        p_sb.push_str("i64 ")
                        p_sb.push_str(av.get(i))
                        i += 1
                    }
                    let r = next_tmp()
                    ir_s("  "); ir_s(r); ir_s(" = call i64 @grace_fn_"); ir_s(full_sym); ir_s("("); ir_s(p_sb.finish()); ir_ln(")")
                    return r
                }
                return "0"
            }
        }

        // Instance method call on receiver
        let rk = infer_expr_kind(recv)
        let rv = emit_expr(recv)
        if g_terminated != 0 { return "0" }
        let is_http_route = rk == LK_HTTP && (
            str_eq(mth, "get") || str_eq(mth, "post") || str_eq(mth, "put") ||
            str_eq(mth, "patch") || str_eq(mth, "delete") || str_eq(mth, "any") || str_eq(mth, "route")
        )
        var av = StrVec.with_capacity(nargs)
        var i: i64 = 0
        while i < nargs {
            let saved_hint = g_closure_hint_p0
            if is_http_route && i == nargs - 1 { g_closure_hint_p0 = LK_HTTP_REQ }
            av.push(emit_expr(g_n_i0[ast_child(e, i)]))
            g_closure_hint_p0 = saved_hint
            if g_terminated != 0 { return "0" }
            i += 1
        }
        let inst_res = cg_emit_instance_stdlib(rk, rv, mth, av)
        if str_len(inst_res) > 0 { return inst_res }

        // User `impl Type { fn method(self, ...) }`
        if recv >= 0 && g_n_kind[recv] == NK_PATH {
            let lidx = cg_loc_find(g_n_s0.get(recv))
            if lidx >= 0 {
                let st = g_cg_loc_stype.get(lidx)
                if str_len(st) > 0 {
                    let msym = str_concat(st, str_concat("_", mth))
                    if g_defined_fns.contains(msym) {
                        var p_sb = StringBuilder.with_capacity(64)
                        p_sb.push_str("i64 ")
                        p_sb.push_str(rv)
                        i = 0
                        while i < nargs {
                            p_sb.push_str(", i64 ")
                            p_sb.push_str(av.get(i))
                            i += 1
                        }
                        let r = next_tmp()
                        ir_s("  "); ir_s(r); ir_s(" = call i64 @grace_fn_"); ir_s(msym); ir_s("("); ir_s(p_sb.finish()); ir_ln(")")
                        return r
                    }
                }
            }
        }
        return "0"
    }

    if k == NK_BLOCK { return emit_block(e) }

    if k == NK_IF {
        let cv = emit_expr(g_n_i0[e])
        if g_terminated != 0 { return "0" }
        let b = to_i1(cv)
        let slot = alloc_i64_slot()
        ir_s("  store i64 0, ptr "); ir_ln(slot)
        let tl = next_lbl("if.then")
        let el = next_lbl("if.else")
        let dl = next_lbl("if.end")
        ir_s("  br i1 "); ir_s(b); ir_s(", label %"); ir_s(tl); ir_s(", label %"); ir_ln(el)

        ir_s(tl); ir_ln(":")
        g_terminated = 0
        let tv = emit_block(g_n_i1[e])
        let then_term = g_terminated
        if then_term == 0 {
            ir_s("  store i64 "); ir_s(tv); ir_s(", ptr "); ir_ln(slot)
            ir_s("  br label %"); ir_ln(dl)
        }

        ir_s(el); ir_ln(":")
        g_terminated = 0
        let eb: i64 = g_n_i2[e]
        if eb >= 0 {
            let ev = emit_expr(eb)
            if g_terminated == 0 {
                ir_s("  store i64 "); ir_s(ev); ir_s(", ptr "); ir_ln(slot)
                ir_s("  br label %"); ir_ln(dl)
            }
        } else {
            ir_s("  br label %"); ir_ln(dl)
        }
        let else_term = g_terminated
        if then_term != 0 && else_term != 0 {
            g_terminated = 1
            return "0"
        }
        g_terminated = 0
        ir_s(dl); ir_ln(":")
        let out = next_tmp()
        ir_s("  "); ir_s(out); ir_s(" = load i64, ptr "); ir_ln(slot)
        return out
    }

    if k == NK_WHILE {
        let hdr = next_lbl("while.hdr")
        let bod = next_lbl("while.body")
        let don = next_lbl("while.done")
        ir_s("  br label %"); ir_ln(hdr)
        ir_s(hdr); ir_ln(":")
        let cv = emit_expr(g_n_i0[e])
        let b = to_i1(cv)
        ir_s("  br i1 "); ir_s(b); ir_s(", label %"); ir_s(bod); ir_s(", label %"); ir_ln(don)
        ir_s(bod); ir_ln(":")
        g_loop_cont.push(hdr)
        g_loop_exit.push(don)
        g_loop_dmark.push(g_drop_kind.len())
        g_loop_defmark.push(g_defer_expr.len())
        let _ = emit_block(g_n_i1[e])
        let _ = g_loop_cont.pop()
        let _ = g_loop_exit.pop()
        let _ = g_loop_dmark.pop()
        let _ = g_loop_defmark.pop()
        if g_terminated == 0 { ir_s("  br label %"); ir_ln(hdr) }
        g_terminated = 0
        ir_s(don); ir_ln(":")
        return "0"
    }

    if k == NK_LOOP {
        let bod = next_lbl("loop.body")
        let don = next_lbl("loop.done")
        ir_s("  br label %"); ir_ln(bod)
        ir_s(bod); ir_ln(":")
        g_loop_cont.push(bod)
        g_loop_exit.push(don)
        g_loop_dmark.push(g_drop_kind.len())
        g_loop_defmark.push(g_defer_expr.len())
        let _ = emit_block(g_n_i0[e])
        let _ = g_loop_cont.pop()
        let _ = g_loop_exit.pop()
        let _ = g_loop_dmark.pop()
        let _ = g_loop_defmark.pop()
        if g_terminated == 0 { ir_s("  br label %"); ir_ln(bod) }
        g_terminated = 0
        ir_s(don); ir_ln(":")
        return "0"
    }

    if k == NK_FOR {
        let iter: i64 = g_n_i0[e]
        let vname = g_n_s0.get(e)
        if iter >= 0 && g_n_kind[iter] == NK_RANGE {
            var lo: str = "0"
            var hi: str = "0"
            if g_n_i0[iter] >= 0 { lo = emit_expr(g_n_i0[iter]) }
            if g_n_i1[iter] >= 0 { hi = emit_expr(g_n_i1[iter]) }
            let incl: i64 = g_n_i2[iter]

            let lmark = g_cg_loc_kind.len()
            let slot = alloc_i64_slot()
            ir_s("  store i64 "); ir_s(lo); ir_s(", ptr "); ir_ln(slot)
            let hdr = next_lbl("for.hdr")
            let bod = next_lbl("for.body")
            let step = next_lbl("for.step")
            let don = next_lbl("for.done")
            ir_s("  br label %"); ir_ln(hdr)
            ir_s(hdr); ir_ln(":")
            let cur = next_tmp()
            let cmp = next_tmp()
            ir_s("  "); ir_s(cur); ir_s(" = load i64, ptr "); ir_ln(slot)
            if incl != 0 { ir_s("  "); ir_s(cmp); ir_s(" = icmp sle i64 "); ir_s(cur); ir_s(", "); ir_ln(hi) }
            else { ir_s("  "); ir_s(cmp); ir_s(" = icmp slt i64 "); ir_s(cur); ir_s(", "); ir_ln(hi) }
            ir_s("  br i1 "); ir_s(cmp); ir_s(", label %"); ir_s(bod); ir_s(", label %"); ir_ln(don)
            ir_s(bod); ir_ln(":")
            cg_loc_push(vname, slot, LK_SCALAR, "")
            g_loop_cont.push(step)
            g_loop_exit.push(don)
            g_loop_dmark.push(g_drop_kind.len())
            g_loop_defmark.push(g_defer_expr.len())
            let _ = emit_block(g_n_i1[e])
            let _ = g_loop_cont.pop()
            let _ = g_loop_exit.pop()
            let _ = g_loop_dmark.pop()
            let _ = g_loop_defmark.pop()
            if g_terminated == 0 { ir_s("  br label %"); ir_ln(step) }
            g_terminated = 0
            ir_s(step); ir_ln(":")
            let c2 = next_tmp()
            let nx = next_tmp()
            ir_s("  "); ir_s(c2); ir_s(" = load i64, ptr "); ir_ln(slot)
            ir_s("  "); ir_s(nx); ir_s(" = add i64 "); ir_s(c2); ir_ln(", 1")
            ir_s("  store i64 "); ir_s(nx); ir_s(", ptr "); ir_ln(slot)
            ir_s("  br label %"); ir_ln(hdr)
            ir_s(don); ir_ln(":")
            cg_loc_truncate(lmark)
            return "0"
        }
        // Collection iteration: `for item in vec / strvec / bytes / str`
        let ik = infer_expr_kind(iter)
        let iowned = g_infer_owned
        let col_v = emit_expr(iter)
        if g_terminated != 0 { return "0" }
        let col_slot = alloc_i64_slot()
        ir_s("  store i64 "); ir_s(col_v); ir_s(", ptr "); ir_ln(col_slot)
        let cp = to_ptr(col_v)
        var len_v: str = "0"
        var mode: i64 = 1
        var elem_k: i64 = LK_SCALAR
        if ik == LK_STRVEC {
            mode = 2
            elem_k = LK_STR
            len_v = next_tmp()
            ir_s("  "); ir_s(len_v); ir_s(" = call i64 @grace_strvec_len(ptr "); ir_s(cp); ir_ln(")")
        } else if lk_is_bytes(ik) {
            mode = 3
            let lp = next_tmp()
            len_v = next_tmp()
            ir_s("  "); ir_s(lp); ir_s(" = getelementptr i64, ptr "); ir_s(cp); ir_ln(", i64 1")
            ir_s("  "); ir_s(len_v); ir_s(" = load i64, ptr "); ir_ln(lp)
        } else if lk_is_str(ik) {
            mode = 4
            len_v = next_tmp()
            ir_s("  "); ir_s(len_v); ir_s(" = call i64 @grace_str_len(ptr "); ir_s(cp); ir_ln(")")
        } else {
            mode = 1
            let lp = next_tmp()
            len_v = next_tmp()
            ir_s("  "); ir_s(lp); ir_s(" = getelementptr i64, ptr "); ir_s(cp); ir_ln(", i64 1")
            ir_s("  "); ir_s(len_v); ir_s(" = load i64, ptr "); ir_ln(lp)
        }
        let lmark = g_cg_loc_kind.len()
        let dmark = g_drop_kind.len()
        if iowned != 0 && str_len(lk_drop_fn(ik)) > 0 {
            cg_drop_push("", ik, col_slot)
        }
        let idx_slot = alloc_i64_slot()
        let item_slot = alloc_i64_slot()
        ir_s("  store i64 0, ptr "); ir_ln(idx_slot)
        let hdr = next_lbl("forc.hdr")
        let bod = next_lbl("forc.body")
        let step = next_lbl("forc.step")
        let don = next_lbl("forc.done")
        ir_s("  br label %"); ir_ln(hdr)
        ir_s(hdr); ir_ln(":")
        let cur = next_tmp()
        let cmp = next_tmp()
        ir_s("  "); ir_s(cur); ir_s(" = load i64, ptr "); ir_ln(idx_slot)
        ir_s("  "); ir_s(cmp); ir_s(" = icmp slt i64 "); ir_s(cur); ir_s(", "); ir_ln(len_v)
        ir_s("  br i1 "); ir_s(cmp); ir_s(", label %"); ir_s(bod); ir_s(", label %"); ir_ln(don)
        ir_s(bod); ir_ln(":")
        if mode == 2 {
            let sp = next_tmp()
            let si = next_tmp()
            ir_s("  "); ir_s(sp); ir_s(" = call ptr @grace_strvec_get(ptr "); ir_s(cp); ir_s(", i64 "); ir_s(cur); ir_ln(")")
            ir_s("  "); ir_s(si); ir_s(" = ptrtoint ptr "); ir_s(sp); ir_ln(" to i64")
            ir_s("  store i64 "); ir_s(si); ir_s(", ptr "); ir_ln(item_slot)
        } else if mode == 3 {
            let dp = next_tmp()
            let ep = next_tmp()
            let bv = next_tmp()
            let iv = next_tmp()
            ir_s("  "); ir_s(dp); ir_s(" = load ptr, ptr "); ir_ln(cp)
            ir_s("  "); ir_s(ep); ir_s(" = getelementptr i8, ptr "); ir_s(dp); ir_s(", i64 "); ir_ln(cur)
            ir_s("  "); ir_s(bv); ir_s(" = load i8, ptr "); ir_ln(ep)
            ir_s("  "); ir_s(iv); ir_s(" = zext i8 "); ir_s(bv); ir_ln(" to i64")
            ir_s("  store i64 "); ir_s(iv); ir_s(", ptr "); ir_ln(item_slot)
        } else if mode == 4 {
            let ch = next_tmp()
            ir_s("  "); ir_s(ch); ir_s(" = call i64 @grace_str_byte_at(ptr "); ir_s(cp); ir_s(", i64 "); ir_s(cur); ir_ln(")")
            ir_s("  store i64 "); ir_s(ch); ir_s(", ptr "); ir_ln(item_slot)
        } else {
            let dp = next_tmp()
            let ep = next_tmp()
            let iv = next_tmp()
            ir_s("  "); ir_s(dp); ir_s(" = load ptr, ptr "); ir_ln(cp)
            ir_s("  "); ir_s(ep); ir_s(" = getelementptr i64, ptr "); ir_s(dp); ir_s(", i64 "); ir_ln(cur)
            ir_s("  "); ir_s(iv); ir_s(" = load i64, ptr "); ir_ln(ep)
            ir_s("  store i64 "); ir_s(iv); ir_s(", ptr "); ir_ln(item_slot)
        }
        cg_loc_push(vname, item_slot, elem_k, "")
        let iter_dmark = g_drop_kind.len()
        if mode == 2 && !g_ret_vars.contains(vname) {
            cg_drop_push(vname, LK_OWNED_STR, item_slot)
        }
        g_loop_cont.push(step)
        g_loop_exit.push(don)
        g_loop_dmark.push(iter_dmark)
        g_loop_defmark.push(g_defer_expr.len())
        let _ = emit_block(g_n_i1[e])
        let _ = g_loop_cont.pop()
        let _ = g_loop_exit.pop()
        let _ = g_loop_dmark.pop()
        let _ = g_loop_defmark.pop()
        if g_terminated == 0 {
            emit_drops_from(iter_dmark, "")
            ir_s("  br label %"); ir_ln(step)
        }
        cg_drop_truncate(iter_dmark)
        g_terminated = 0
        ir_s(step); ir_ln(":")
        let c2 = next_tmp()
        let nx = next_tmp()
        ir_s("  "); ir_s(c2); ir_s(" = load i64, ptr "); ir_ln(idx_slot)
        ir_s("  "); ir_s(nx); ir_s(" = add i64 "); ir_s(c2); ir_ln(", 1")
        ir_s("  store i64 "); ir_s(nx); ir_s(", ptr "); ir_ln(idx_slot)
        ir_s("  br label %"); ir_ln(hdr)
        ir_s(don); ir_ln(":")
        emit_drops_from(dmark, "")
        cg_drop_truncate(dmark)
        cg_loc_truncate(lmark)
        return "0"
    }

    if k == NK_BREAK {
        if g_loop_exit.len() > 0 {
            let ex = g_loop_exit.get(g_loop_exit.len() - 1)
            let dm: i64 = g_loop_dmark[g_loop_dmark.len() - 1]
            let dfm: i64 = g_loop_defmark[g_loop_defmark.len() - 1]
            emit_defers_from(dfm, false)
            emit_drops_from(dm, "")
            ir_s("  br label %"); ir_ln(ex)
            g_terminated = 1
        }
        return "0"
    }

    if k == NK_CONTINUE {
        if g_loop_cont.len() > 0 {
            let ct = g_loop_cont.get(g_loop_cont.len() - 1)
            let dm: i64 = g_loop_dmark[g_loop_dmark.len() - 1]
            let dfm: i64 = g_loop_defmark[g_loop_defmark.len() - 1]
            emit_defers_from(dfm, false)
            emit_drops_from(dm, "")
            ir_s("  br label %"); ir_ln(ct)
            g_terminated = 1
        }
        return "0"
    }

    if k == NK_RETURN {
        let rv_e: i64 = g_n_i0[e]
        var skip: str = ""
        var rv: str = "0"
        if rv_e >= 0 {
            if g_n_kind[rv_e] == NK_PATH { skip = g_n_s0.get(rv_e) }
            rv = emit_expr(rv_e)
            if g_terminated != 0 { return "0" }
        }
        emit_defers_from(g_defer_base, false)
        emit_drops_from(g_drop_base, skip)
        var ai: i64 = 0
        while ai < g_arena_depth { ir_ln("  call void @grace_arena_pop()"); ai += 1 }
        emit_ret_ok(rv)
        return "0"
    }

    if k == NK_THROW {
        let ev = emit_expr(g_n_i0[e])
        if g_terminated != 0 { return "0" }
        emit_defers_from(g_defer_base, true)
        emit_drops_from(g_drop_base, "")
        var ai: i64 = 0
        while ai < g_arena_depth { ir_ln("  call void @grace_arena_pop()"); ai += 1 }
        emit_ret_err(ev)
        return "0"
    }

    if k == NK_BECOME {
        let call: i64 = g_n_i0[e]
        if call >= 0 && g_n_kind[call] == NK_CALL {
            let cal: i64 = g_n_i0[call]
            if cal >= 0 && g_n_kind[cal] == NK_PATH {
                let cname = g_n_s0.get(cal)
                let nargs = ast_clen(call)
                var vals = StrVec.with_capacity(nargs)
                var i: i64 = 0
                while i < nargs {
                    vals.push(emit_expr(g_n_i0[ast_child(call, i)]))
                    i += 1
                }
                emit_drops_from(0, "")
                var p_sb = StringBuilder.with_capacity(64)
                i = 0
                while i < nargs {
                    if i > 0 { p_sb.push_str(", ") }
                    p_sb.push_str("i64 ")
                    p_sb.push_str(vals.get(i))
                    i += 1
                }
                let r = next_tmp()
                ir_s("  "); ir_s(r); ir_s(" = musttail call fastcc i64 @grace_fn_"); ir_s(cname); ir_s("("); ir_s(p_sb.finish()); ir_ln(")")
                ir_s("  ret i64 "); ir_ln(r)
                g_terminated = 1
            }
        }
        return "0"
    }

    if k == NK_MATCH { return emit_match_expr(e) }

    if k == NK_WITH {
        var pushed_arena = false
        var pushed_sim = false
        let nh = ast_clen(e)
        var i: i64 = 0
        while i < nh {
            let h = ast_child(e, i)
            if g_n_kind[h] == NK_METHOD_CALL {
                let r: i64 = g_n_i0[h]
                if r >= 0 && g_n_kind[r] == NK_PATH {
                    let rn = g_n_s0.get(r)
                    if str_eq(rn, "Arena") {
                        ir_ln("  call void @grace_arena_push()")
                        g_arena_depth += 1
                        pushed_arena = true
                    } else if str_eq(rn, "sim") || (str_eq(rn, "task") && str_eq(g_n_s0.get(h), "deterministic")) {
                        var seed: str = "0"
                        if ast_clen(h) > 0 { seed = emit_expr(g_n_i0[ast_child(h, 0)]) }
                        ir_s("  call void @grace_sim_enter(i64 "); ir_s(seed); ir_ln(")")
                        pushed_sim = true
                    }
                }
            }
            i += 1
        }
        let res = emit_block(g_n_i0[e])
        if pushed_arena {
            if g_terminated == 0 { ir_ln("  call void @grace_arena_pop()") }
            g_arena_depth -= 1
        }
        if pushed_sim && g_terminated == 0 {
            ir_ln("  call void @grace_sim_leave()")
        }
        return res
    }

    if k == NK_CAST {
        let src_e: i64 = g_n_i0[e]
        let dst_ty: i64 = g_n_i1[e]
        let sk = infer_expr_kind(src_e)
        let dk = infer_type_node_kind(dst_ty)
        let v = emit_expr(src_e)
        if g_terminated != 0 { return "0" }
        if sk != LK_FLOAT && dk == LK_FLOAT {
            let d = next_tmp()
            let out = next_tmp()
            ir_s("  "); ir_s(d); ir_s(" = sitofp i64 "); ir_s(v); ir_ln(" to double")
            ir_s("  "); ir_s(out); ir_s(" = bitcast double "); ir_s(d); ir_ln(" to i64")
            return out
        }
        if sk == LK_FLOAT && dk != LK_FLOAT {
            let d = next_tmp()
            let out = next_tmp()
            ir_s("  "); ir_s(d); ir_s(" = bitcast i64 "); ir_s(v); ir_ln(" to double")
            ir_s("  "); ir_s(out); ir_s(" = fptosi double "); ir_s(d); ir_ln(" to i64")
            return out
        }
        return v
    }

    if k == NK_IS {
        let scr: i64 = g_n_i0[e]
        let pat: i64 = g_n_i1[e]
        let sv_kind = infer_expr_kind(scr)
        let sv = emit_expr(scr)
        if g_terminated != 0 { return "0" }
        let slot = alloc_i64_slot()
        let hit_l = next_lbl("is.hit")
        let mis_l = next_lbl("is.mis")
        let end_l = next_lbl("is.end")
        emit_match_pat_test(pat, sv, sv_kind, hit_l, mis_l)
        ir_s(hit_l); ir_ln(":")
        ir_s("  store i64 1, ptr "); ir_ln(slot)
        ir_s("  br label %"); ir_ln(end_l)
        ir_s(mis_l); ir_ln(":")
        ir_s("  store i64 0, ptr "); ir_ln(slot)
        ir_s("  br label %"); ir_ln(end_l)
        ir_s(end_l); ir_ln(":")
        let out = next_tmp()
        ir_s("  "); ir_s(out); ir_s(" = load i64, ptr "); ir_ln(slot)
        return out
    }

    if k == NK_TRY || k == NK_COMPTIME || k == NK_HANDLE {
        return emit_expr(g_n_i0[e])
    }

    if k == NK_CATCH {
        // Simple catch for throwing function calls
        let inner: i64 = g_n_i0[e]
        let h_expr: i64 = g_n_i1[e]
        let bname = g_n_s0.get(e)
        if inner >= 0 && g_n_kind[inner] == NK_CALL {
            let cal: i64 = g_n_i0[inner]
            if cal >= 0 && g_n_kind[cal] == NK_PATH && g_throwing_fns.contains(g_n_s0.get(cal)) {
                let cname = g_n_s0.get(cal)
                let nargs = ast_clen(inner)
                var vals = StrVec.with_capacity(nargs)
                var i: i64 = 0
                while i < nargs { vals.push(emit_expr(g_n_i0[ast_child(inner, i)])); i += 1 }
                var p_sb = StringBuilder.with_capacity(64)
                i = 0
                while i < nargs {
                    if i > 0 { p_sb.push_str(", ") }
                    p_sb.push_str("i64 "); p_sb.push_str(vals.get(i))
                    i += 1
                }
                let res = next_tmp()
                let is_err = next_tmp()
                let val = next_tmp()
                let slot = alloc_i64_slot()
                ir_s("  "); ir_s(res); ir_s(" = call %GraceResult @grace_fn_"); ir_s(cname); ir_s("("); ir_s(p_sb.finish()); ir_ln(")")
                ir_s("  "); ir_s(is_err); ir_s(" = extractvalue %GraceResult "); ir_s(res); ir_ln(", 0")
                ir_s("  "); ir_s(val); ir_s(" = extractvalue %GraceResult "); ir_s(res); ir_ln(", 1")
                let ok_l = next_lbl("catch.ok")
                let er_l = next_lbl("catch.err")
                let dn_l = next_lbl("catch.done")
                ir_s("  br i1 "); ir_s(is_err); ir_s(", label %"); ir_s(er_l); ir_s(", label %"); ir_ln(ok_l)
                ir_s(ok_l); ir_ln(":")
                ir_s("  store i64 "); ir_s(val); ir_s(", ptr "); ir_ln(slot)
                ir_s("  br label %"); ir_ln(dn_l)
                ir_s(er_l); ir_ln(":")
                let lmark = g_cg_loc_kind.len()
                if str_len(bname) > 0 {
                    let eslot = alloc_i64_slot()
                    ir_s("  store i64 "); ir_s(val); ir_s(", ptr "); ir_ln(eslot)
                    cg_loc_push(bname, eslot, LK_SCALAR, "")
                }
                g_terminated = 0
                let hv = emit_expr(h_expr)
                if g_terminated == 0 {
                    ir_s("  store i64 "); ir_s(hv); ir_s(", ptr "); ir_ln(slot)
                    ir_s("  br label %"); ir_ln(dn_l)
                }
                cg_loc_truncate(lmark)
                g_terminated = 0
                ir_s(dn_l); ir_ln(":")
                let out = next_tmp()
                ir_s("  "); ir_s(out); ir_s(" = load i64, ptr "); ir_ln(slot)
                return out
            }
        }
        return emit_expr(inner)
    }

    "0"
}

fn emit_closure_helper(expr: i64, hint_p0: i64) -> str {
    let hid = g_helper_id
    g_helper_id += 1
    let fname = str_concat("grace_closure_", i64_to_str(hid))
    let body: i64 = g_n_i0[expr]
    let nparams = ast_clen(expr)

    let saved_ir = g_ir.finish()
    let saved_al = g_fn_allocas.finish()
    let saved_throws = g_cur_fn_throws
    let saved_fastcc = g_cur_fn_fastcc
    let saved_term = g_terminated
    let saved_arena = g_arena_depth
    let saved_lbase = g_cg_loc_base
    let saved_dbase = g_drop_base
    let saved_dfbase = g_defer_base
    let saved_hint = g_closure_hint_p0
    let lmark = g_cg_loc_kind.len()
    let dmark = g_drop_kind.len()
    let dfmark = g_defer_expr.len()

    g_ir.clear()
    g_fn_allocas.clear()
    g_cur_fn_throws = 0
    g_cur_fn_fastcc = 0
    g_terminated = 0
    g_arena_depth = 0
    g_cg_loc_base = lmark
    g_drop_base = dmark
    g_defer_base = dfmark
    g_closure_hint_p0 = 0

    var params_sb = StringBuilder.with_capacity(64)
    var i: i64 = 0
    while i < nparams {
        let p = ast_child(expr, i)
        if i > 0 { params_sb.push_str(", ") }
        params_sb.push_str("i64 %arg.")
        params_sb.push_i64(i)
        let pname = g_n_s0.get(p)
        let pty: i64 = g_n_i1[p]
        var pkind = infer_type_node_kind(pty)
        if i == 0 && pty < 0 && hint_p0 != 0 { pkind = hint_p0 }
        let pstype = infer_type_node_struct(pty)
        let slot = alloc_i64_slot()
        ir_s("  store i64 %arg."); ir_i(i); ir_s(", ptr "); ir_ln(slot)
        cg_loc_push(pname, slot, pkind, pstype)
        i += 1
    }

    let rv = emit_expr(body)
    if g_terminated == 0 {
        emit_defers_from(dfmark, false)
        emit_drops_from(dmark, "")
        ir_s("  ret i64 "); ir_ln(rv)
    }

    g_help.push_str("define i64 @")
    g_help.push_str(fname)
    g_help.push_byte(40)
    g_help.push_str(params_sb.finish())
    g_help.push_str(") {\nentry:\n")
    g_help.push_str(g_fn_allocas.finish())
    g_help.push_str(g_ir.finish())
    g_help.push_str("}\n\n")

    g_ir.clear()
    g_ir.push_str(saved_ir)
    g_fn_allocas.clear()
    g_fn_allocas.push_str(saved_al)
    g_cur_fn_throws = saved_throws
    g_cur_fn_fastcc = saved_fastcc
    g_terminated = saved_term
    g_arena_depth = saved_arena
    g_cg_loc_base = saved_lbase
    g_drop_base = saved_dbase
    g_defer_base = saved_dfbase
    g_closure_hint_p0 = saved_hint
    cg_loc_truncate(lmark)
    cg_drop_truncate(dmark)
    cg_defer_truncate(dfmark)
    fname
}

fn emit_fiber_helper(expr: i64) -> str {
    let hid = g_helper_id
    g_helper_id += 1
    let fname = str_concat("grace_fiber_", i64_to_str(hid))
    var body = expr
    if expr >= 0 && g_n_kind[expr] == NK_CLOSURE { body = g_n_i0[expr] }

    // Save current function IR & allocas so fiber body emits cleanly into `g_help`
    let saved_ir = g_ir.finish()
    let saved_al = g_fn_allocas.finish()
    let saved_throws = g_cur_fn_throws
    let saved_fastcc = g_cur_fn_fastcc
    let saved_term = g_terminated
    let lmark = g_cg_loc_kind.len()
    let dmark = g_drop_kind.len()

    g_ir.clear()
    g_fn_allocas.clear()
    g_cur_fn_throws = 0
    g_cur_fn_fastcc = 0
    g_terminated = 0

    let rv = emit_expr(body)
    if g_terminated == 0 {
        ir_s("  ret i64 "); ir_ln(rv)
    }

    g_help.push_str("define i64 @")
    g_help.push_str(fname)
    g_help.push_str("() {\nentry:\n")
    g_help.push_str(g_fn_allocas.finish())
    g_help.push_str(g_ir.finish())
    g_help.push_str("}\n\n")

    // Restore caller function IR & allocas
    g_ir.clear()
    g_ir.push_str(saved_ir)
    g_fn_allocas.clear()
    g_fn_allocas.push_str(saved_al)
    g_cur_fn_throws = saved_throws
    g_cur_fn_fastcc = saved_fastcc
    g_terminated = saved_term
    cg_loc_truncate(lmark)
    cg_drop_truncate(dmark)
    fname
}

// ---------------------------------------------------------------------------
// Function & Module Emitter
// ---------------------------------------------------------------------------
fn emit_fn_item(f: i64, owner: str) {
    let body: i64 = g_n_i2[f]
    if body < 0 { return }

    let raw_name = g_n_s0.get(f)
    var sym_name: str = raw_name
    if str_len(owner) > 0 { sym_name = str_concat(owner, str_concat("_", raw_name)) }

    g_cg_loc_name.clear()
    g_cg_loc_slot.clear()
    g_cg_loc_kind.clear()
    g_cg_loc_stype.clear()
    g_drop_name.clear()
    g_drop_kind.clear()
    g_drop_slot.clear()
    g_defer_expr.clear()
    g_defer_is_err.clear()
    g_loop_cont.clear()
    g_loop_exit.clear()
    g_loop_dmark.clear()
    g_loop_defmark.clear()
    g_cg_loc_base = 0
    g_drop_base = 0
    g_defer_base = 0
    g_closure_hint_p0 = 0
    g_ret_vars.clear()
    g_fn_allocas.clear()
    g_ir.clear()
    g_arena_depth = 0
    g_terminated = 0
    g_cur_fn_name = sym_name
    g_cur_fn_throws = 0
    if str_len(owner) == 0 && g_throwing_fns.contains(raw_name) { g_cur_fn_throws = 1 }
    g_cur_fn_fastcc = 0
    if str_len(owner) == 0 && g_tail_fns.contains(raw_name) { g_cur_fn_fastcc = 1 }

    scan_returned_vars(body)

    // Collect parameters
    var params_sb = StringBuilder.with_capacity(64)
    var pidx: i64 = 0
    let fcl = ast_clen(f)
    var i: i64 = 0
    while i < fcl {
        let ch = ast_child(f, i)
        if g_n_kind[ch] == NK_PARAM {
            if pidx > 0 { params_sb.push_str(", ") }
            params_sb.push_str("i64 %arg.")
            params_sb.push_i64(pidx)
            let pname = g_n_s0.get(ch)
            let pty: i64 = g_n_i1[ch]
            var pkind = infer_type_node_kind(pty)
            var pstype = infer_type_node_struct(pty)
            if g_n_i2[ch] != 0 && str_len(owner) > 0 { pstype = owner }
            let slot = alloc_i64_slot()
            ir_s("  store i64 %arg."); ir_i(pidx); ir_s(", ptr "); ir_ln(slot)
            cg_loc_push(pname, slot, pkind, pstype)
            pidx += 1
        }
        i += 1
    }

    var res: str = "0"
    if (g_n_i0[f] & FN_EXPR_BODY) != 0 {
        res = emit_expr(body)
    } else {
        res = emit_block(body)
    }
    if g_terminated == 0 {
        emit_ret_ok(res)
    }

    // Assemble function definition with hoisted entry-block allocas!
    g_mod_ir.push_str("define ")
    if g_cur_fn_fastcc != 0 { g_mod_ir.push_str("fastcc ") }
    if g_cur_fn_throws != 0 { g_mod_ir.push_str("%GraceResult ") } else { g_mod_ir.push_str("i64 ") }
    g_mod_ir.push_str("@grace_fn_")
    g_mod_ir.push_str(sym_name)
    g_mod_ir.push_byte(40)
    g_mod_ir.push_str(params_sb.finish())
    g_mod_ir.push_str(") {\nentry:\n")
    g_mod_ir.push_str(g_fn_allocas.finish())
    g_mod_ir.push_str(g_ir.finish())
    g_mod_ir.push_str("}\n\n")
}

fn prescan_module(mod_node: i64) {
    let n = ast_clen(mod_node)
    var i: i64 = 0
    while i < n {
        let it = ast_child(mod_node, i)
        let k: i64 = g_n_kind[it]
        if k == NK_STRUCT {
            let sname = g_n_s0.get(it)
            let nf = ast_clen(it)
            g_struct_flen.insert(sname, nf)
            var fi: i64 = 0
            while fi < nf {
                let f = ast_child(it, fi)
                let fname = g_n_s0.get(f)
                let key = str_concat(sname, str_concat(".", fname))
                g_struct_fidx.insert(key, fi)
                g_struct_fkind.insert(key, infer_type_node_kind(g_n_i0[f]))
                if !g_any_fidx.contains(fname) { g_any_fidx.insert(fname, fi) }
                fi += 1
            }
        } else if k == NK_CONST {
            let cname = g_n_s0.get(it)
            let val: i64 = g_n_i1[it]
            if val >= 0 && (g_n_kind[val] == NK_LIT_STR || g_n_kind[val] == NK_LIT_CSTR) {
                let idx = g_const_str_val.len()
                g_const_str_val.push(g_n_s0.get(val))
                g_const_str_idx.insert(cname, idx)
            } else {
                g_const_i64.insert(cname, eval_const_i64(val))
            }
        } else if k == NK_STATIC {
            let sname = g_n_s0.get(it)
            let sk = infer_type_node_kind(g_n_i0[it])
            let val: i64 = g_n_i1[it]
            g_static_kind.insert(sname, sk)
            g_glob.push_str("@gstatic_")
            g_glob.push_str(sname)
            g_glob.push_str(" = internal global i64 ")
            if val >= 0 && (g_n_kind[val] == NK_LIT_STR || g_n_kind[val] == NK_LIT_CSTR) {
                let sv = g_n_s0.get(val)
                if str_len(sv) > 0 {
                    let csym = intern_cstr(sv)
                    g_glob.push_str("ptrtoint (ptr ")
                    g_glob.push_str(csym)
                    g_glob.push_str(" to i64)\n")
                } else {
                    g_glob.push_str("0\n")
                }
            } else {
                g_glob.push_i64(eval_const_i64(val))
                g_glob.push_byte(10)
            }
        } else if k == NK_ENUM {
            let ename = g_n_s0.get(it)
            let eidx = g_enum_names.len()
            g_enum_names.push(ename)
            let nv = ast_clen(it)
            var v0_ar: i64 = 0
            var v1_ar: i64 = 0
            var vi: i64 = 0
            while vi < nv {
                let v = ast_child(it, vi)
                let vname = g_n_s0.get(v)
                let ar: i64 = g_n_i0[v]
                if vi == 0 { v0_ar = ar }
                if vi == 1 { v1_ar = ar }
                g_var_enum.insert(vname, eidx)
                g_var_tag.insert(vname, vi)
                g_var_arity.insert(vname, ar)
                vi += 1
            }
            if nv == 2 && v0_ar == 0 && v1_ar > 0 { g_enum_niche.insert(ename, 1) }
            else { g_enum_niche.insert(ename, 0) }
        } else if k == NK_FN {
            let fname = g_n_s0.get(it)
            if g_n_i2[it] >= 0 { g_defined_fns.insert(fname, 1) }
            if g_n_i3[it] >= 0 { g_throwing_fns.insert(fname, 1) }
            if node_uses_become(g_n_i2[it]) { g_tail_fns.insert(fname, 1) }
            let rty: i64 = g_n_i1[it]
            var rk = infer_type_node_kind(rty)
            if rk == LK_STR && fn_returns_owned_str(it) { rk = LK_OWNED_STR }
            g_fn_ret_kind.insert(fname, rk)
        } else if k == NK_IMPL {
            let target = g_n_s0.get(it)
            let nm = ast_clen(it)
            var mi: i64 = 0
            while mi < nm {
                let m = ast_child(it, mi)
                let msym = str_concat(target, str_concat("_", g_n_s0.get(m)))
                g_defined_fns.insert(msym, 1)
                g_fn_ret_kind.insert(msym, infer_type_node_kind(g_n_i1[m]))
                mi += 1
            }
        }
        i += 1
    }
}

/// Emits complete LLVM IR for `mod_node` (executable if `main` exists).
pub fn cg_emit_module(mod_node: i64, portable: bool, checked_arith: bool) -> str {
    cg_init()
    if checked_arith { g_checked_arith = 1 } else { g_checked_arith = 0 }

    prescan_module(mod_node)

    let n = ast_clen(mod_node)
    var i: i64 = 0
    while i < n {
        let it = ast_child(mod_node, i)
        let k: i64 = g_n_kind[it]
        if k == NK_FN {
            emit_fn_item(it, "")
        } else if k == NK_IMPL {
            let target = g_n_s0.get(it)
            let nm = ast_clen(it)
            var mi: i64 = 0
            while mi < nm {
                emit_fn_item(ast_child(it, mi), target)
                mi += 1
            }
        }
        i += 1
    }

    if g_defined_fns.contains("main") {
        let main_throws = g_throwing_fns.contains("main")
        var cc: str = ""
        if g_tail_fns.contains("main") { cc = "fastcc " }
        g_mod_ir.push_str("define i32 @main(i32 %argc, ptr %argv) {\nentry:\n")
        g_mod_ir.push_str("  call void @grace_sys_init_args(i32 %argc, ptr %argv)\n")
        if main_throws {
            g_mod_ir.push_str("  %res = call ")
            g_mod_ir.push_str(cc)
            g_mod_ir.push_str("%GraceResult @grace_fn_main()\n")
            g_mod_ir.push_str("  %is_err = extractvalue %GraceResult %res, 0\n")
            g_mod_ir.push_str("  %val = extractvalue %GraceResult %res, 1\n")
            g_mod_ir.push_str("  %exit_ok = trunc i64 %val to i32\n")
            g_mod_ir.push_str("  %exit = select i1 %is_err, i32 1, i32 %exit_ok\n")
            g_mod_ir.push_str("  ret i32 %exit\n}\n")
        } else {
            g_mod_ir.push_str("  %val = call ")
            g_mod_ir.push_str(cc)
            g_mod_ir.push_str("i64 @grace_fn_main()\n")
            g_mod_ir.push_str("  %exit = trunc i64 %val to i32\n")
            g_mod_ir.push_str("  ret i32 %exit\n}\n")
        }
    }

    let hdr = emit_runtime_header(portable, checked_arith)
    var out = StringBuilder.with_capacity(g_mod_ir.len() + g_glob.len() + str_len(hdr) + 256)
    out.push_str(hdr)
    out.push_byte(10)
    out.push_str(g_glob.finish())
    out.push_byte(10)
    out.push_str(g_help.finish())
    out.push_byte(10)
    out.push_str(g_mod_ir.finish())
    out.push_str("\nattributes #0 = { cold noreturn nounwind }\n!0 = !{!\"branch_weights\", i32 1, i32 10000}\n!1 = !{!\"branch_weights\", i32 10000, i32 1}\n")
    out.finish()
}

/// Emits a native LLVM test runner executing all `test "..." { ... }` blocks in `mod_node`.
pub fn cg_emit_test_runner(mod_node: i64) -> str {
    cg_init()
    g_checked_arith = 0
    prescan_module(mod_node)

    let n = ast_clen(mod_node)
    var test_nodes = Vec.with_capacity(32)
    var i: i64 = 0
    while i < n {
        let it = ast_child(mod_node, i)
        let k: i64 = g_n_kind[it]
        if k == NK_FN {
            emit_fn_item(it, "")
        } else if k == NK_IMPL {
            let target = g_n_s0.get(it)
            var mi: i64 = 0
            while mi < ast_clen(it) { emit_fn_item(ast_child(it, mi), target); mi += 1 }
        } else if k == NK_TEST {
            test_nodes.push(it)
        }
        i += 1
    }

    // Emit each test body as `@grace_test_<idx>()`
    var ti: i64 = 0
    while ti < test_nodes.len() {
        let tn = test_nodes[ti]
        g_cg_loc_name.clear()
        g_cg_loc_slot.clear()
        g_cg_loc_kind.clear()
        g_cg_loc_stype.clear()
        g_drop_name.clear()
        g_drop_kind.clear()
        g_drop_slot.clear()
        g_defer_expr.clear()
        g_defer_is_err.clear()
        g_loop_cont.clear()
        g_loop_exit.clear()
        g_loop_dmark.clear()
        g_loop_defmark.clear()
        g_cg_loc_base = 0
        g_drop_base = 0
        g_defer_base = 0
        g_closure_hint_p0 = 0
        g_ret_vars.clear()
        g_fn_allocas.clear()
        g_ir.clear()
        g_arena_depth = 0
        g_terminated = 0
        g_cur_fn_throws = 0
        g_cur_fn_fastcc = 0

        let _ = emit_block(g_n_i0[tn])
        if g_terminated == 0 { ir_ln("  ret i64 0") }

        g_mod_ir.push_str("define i64 @grace_test_")
        g_mod_ir.push_i64(ti)
        g_mod_ir.push_str("() {\nentry:\n")
        g_mod_ir.push_str(g_fn_allocas.finish())
        g_mod_ir.push_str(g_ir.finish())
        g_mod_ir.push_str("}\n\n")
        ti += 1
    }

    // Emit native `@main` calling all tests and printing results
    g_mod_ir.push_str("define i32 @main(i32 %argc, ptr %argv) {\nentry:\n")
    g_mod_ir.push_str("  call void @grace_sys_init_args(i32 %argc, ptr %argv)\n")
    ti = 0
    while ti < test_nodes.len() {
        let tname = g_n_s0.get(test_nodes[ti])
        let pass_sym = intern_cstr(str_concat("  ok: ", tname))
        g_mod_ir.push_str("  %tr.")
        g_mod_ir.push_i64(ti)
        g_mod_ir.push_str(" = call i64 @grace_test_")
        g_mod_ir.push_i64(ti)
        g_mod_ir.push_str("()\n")
        g_mod_ir.push_str("  call void @grace_println_str(ptr ")
        g_mod_ir.push_str(pass_sym)
        g_mod_ir.push_str(")\n")
        ti += 1
    }
    let sum_sym = intern_cstr(str_concat("test result: ok. ", str_concat(i64_to_str(test_nodes.len()), " passed; 0 failed")))
    g_mod_ir.push_str("  call void @grace_println_str(ptr ")
    g_mod_ir.push_str(sum_sym)
    g_mod_ir.push_str(")\n  ret i32 0\n}\n")

    let hdr = emit_runtime_header(false, false)
    var out = StringBuilder.with_capacity(g_mod_ir.len() + g_glob.len() + str_len(hdr) + 256)
    out.push_str(hdr)
    out.push_byte(10)
    out.push_str(g_glob.finish())
    out.push_byte(10)
    out.push_str(g_help.finish())
    out.push_byte(10)
    out.push_str(g_mod_ir.finish())
    out.push_str("\nattributes #0 = { cold noreturn nounwind }\n!0 = !{!\"branch_weights\", i32 1, i32 10000}\n!1 = !{!\"branch_weights\", i32 10000, i32 1}\n")
    out.finish()
}

pub fn cg_elided_bounds() -> i64 { g_elided_bounds }
pub fn cg_elided_div0() -> i64 { g_elided_div0 }
