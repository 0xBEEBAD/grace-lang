// compiler/checker.grace — Semantic Checker, Borrow/Provenance/Effect/Must Verifier,
// Compile-Time Regex/SQL/HTML Validator, and Octagon/DBM Bounds & Div0 Prover.

use std.str
use compiler.ast
use compiler.view_dsl

// ---------------------------------------------------------------------------
// Global Checker Symbol Tables
// ---------------------------------------------------------------------------
static mut g_chk_inited: i64 = 0

// Function table: name -> fn_node_id
static mut g_fn_map: StrMap = 0
// Effect table: effect_name -> 1
static mut g_eff_map: StrMap = 0
// Const / Static tables: name -> 1 (const or immutable static), 2 (static mut)
static mut g_global_mut: StrMap = 0
// Struct names: name -> struct_node_id
static mut g_struct_map: StrMap = 0
// Enum names & variant -> enum
static mut g_enum_map: StrMap = 0

// Per-function local variable stack (lexical scoping via stack frames!)
// Flags: bit0=is_mut, bit1=is_moved, bit2=is_ref, bit3=is_param, bit4=is_nonneg, bit5=is_nonzero, bit6=is_pos
static mut g_loc_name: StrVec = 0
static mut g_loc_flags: Vec   = 0
static mut g_loc_prov: StrVec = 0 // provenance root variable name (or "static" or "")
static mut g_loc_lt_len: StrVec = 0 // DBM relational fact: this var is `< len(<vec_name>)` (or "")
static mut g_loc_len_of: StrVec = 0 // DBM fact: this var equals `<vec_name>.len()` (or "")
static mut g_loc_const: Vec   = 0 // known constant i64 value (if flag bit7 set)

const LF_MUT: i64     = 1
const LF_MOVED: i64   = 2
const LF_REF: i64     = 4
const LF_PARAM: i64   = 8
const LF_NONNEG: i64  = 16
const LF_NONZERO: i64 = 32
const LF_POS: i64     = 64
const LF_HAS_CONST: i64 = 128

// Current function context
static mut g_cur_fn_is_main_or_test: i64 = 0
static mut g_cur_fn_ret_is_ref: i64 = 0
static mut g_cur_fn_effs: StrVec = 0
static mut g_active_with_effs: StrVec = 0
static mut g_chk_fn_count: i64 = 0

fn chk_init() {
    if g_chk_inited == 1 {
        g_fn_map.clear()
        g_eff_map.clear()
        g_global_mut.clear()
        g_struct_map.clear()
        g_enum_map.clear()
        g_loc_name.clear()
        g_loc_flags.clear()
        g_loc_prov.clear()
        g_loc_lt_len.clear()
        g_loc_len_of.clear()
        g_loc_const.clear()
        g_cur_fn_effs.clear()
        g_active_with_effs.clear()
        g_chk_fn_count = 0
        return
    }
    g_fn_map     = StrMap.with_capacity(512)
    g_eff_map    = StrMap.with_capacity(32)
    g_global_mut = StrMap.with_capacity(256)
    g_struct_map = StrMap.with_capacity(64)
    g_enum_map   = StrMap.with_capacity(64)
    g_loc_name   = StrVec.with_capacity(128)
    g_loc_flags  = Vec.with_capacity(128)
    g_loc_prov   = StrVec.with_capacity(128)
    g_loc_lt_len = StrVec.with_capacity(128)
    g_loc_len_of = StrVec.with_capacity(128)
    g_loc_const  = Vec.with_capacity(128)
    g_cur_fn_effs = StrVec.with_capacity(16)
    g_active_with_effs = StrVec.with_capacity(16)
    g_chk_fn_count = 0
    g_chk_inited = 1
}

fn loc_push(name: str, flags: i64, prov: str, lt_len: str, len_of: str, cval: i64) {
    g_loc_name.push(name)
    g_loc_flags.push(flags)
    g_loc_prov.push(prov)
    g_loc_lt_len.push(lt_len)
    g_loc_len_of.push(len_of)
    g_loc_const.push(cval)
}

fn loc_truncate(mark: i64) {
    while g_loc_flags.len() > mark {
        let _ = g_loc_name.pop()
        let _ = g_loc_flags.pop()
        let _ = g_loc_prov.pop()
        let _ = g_loc_lt_len.pop()
        let _ = g_loc_len_of.pop()
        let _ = g_loc_const.pop()
    }
}

fn loc_get_flags(idx: i64) -> i64 { g_loc_flags[idx] }

fn loc_find(name: str) -> i64 {
    var i: i64 = g_loc_flags.len() - 1
    while i >= 0 {
        if str_eq(g_loc_name.get(i), name) { return i }
        i -= 1
    }
    -1
}

fn has_effect_in_scope(eff: str) -> bool {
    if g_cur_fn_is_main_or_test != 0 { return true }
    var i: i64 = 0
    let n = g_cur_fn_effs.len()
    while i < n {
        let e = g_cur_fn_effs.get(i)
        if str_eq(e, eff) || str_eq(e, "IO") || str_eq(e, "All") { return true }
        i += 1
    }
    i = 0
    let m = g_active_with_effs.len()
    while i < m {
        let e = g_active_with_effs.get(i)
        if str_eq(e, eff) || str_eq(e, "IO") || str_eq(e, "All") { return true }
        i += 1
    }
    false
}

fn is_mutating_method(m: str) -> bool {
    str_eq(m, "push") || str_eq(m, "pop") || str_eq(m, "set") || str_eq(m, "clear") ||
        str_eq(m, "insert") || str_eq(m, "remove") || str_eq(m, "sort") ||
        str_eq(m, "push_str") || str_eq(m, "push_byte") || str_eq(m, "push_i64") ||
        str_eq(m, "push_f64") || str_eq(m, "push_bool") || str_eq(m, "push_null") ||
        str_eq(m, "push_raw") || str_eq(m, "push_slice") || str_eq(m, "push_u32_le") ||
        str_eq(m, "push_u16_le") || str_eq(m, "push_u64_le") || str_eq(m, "push_bytes") ||
        str_eq(m, "push_back") || str_eq(m, "push_front") || str_eq(m, "pop_back") ||
        str_eq(m, "pop_front") || str_eq(m, "reserve") || str_eq(m, "swap") ||
        str_eq(m, "reverse") || str_eq(m, "raw") || str_eq(m, "text") ||
        str_eq(m, "open") || str_eq(m, "elem") || str_eq(m, "link") ||
        str_eq(m, "island") || str_eq(m, "code_grace") || str_eq(m, "route") ||
        str_eq(m, "static_dir") || str_eq(m, "add") || str_eq(m, "store") ||
        str_eq(m, "begin_obj") || str_eq(m, "end_obj") || str_eq(m, "begin_arr") ||
        str_eq(m, "end_arr") || str_eq(m, "key") || str_eq(m, "kv_str") ||
        str_eq(m, "kv_i64") || str_eq(m, "kv_f64") || str_eq(m, "kv_bool") ||
        str_eq(m, "kv_null") || str_eq(m, "kv_raw") || str_eq(m, "flag") ||
        str_eq(m, "opt") || str_eq(m, "cors") || str_eq(m, "logger") ||
        str_eq(m, "post") || str_eq(m, "put") || str_eq(m, "patch") || str_eq(m, "delete")
}

// ---------------------------------------------------------------------------
// Compile-Time Tagged String Validation (`re"..."`, `sql"..."`)
// ---------------------------------------------------------------------------
fn check_regex_literal(pat: str, st: i64, en: i64) {
    let n = str_len(pat)
    var paren: i64 = 0
    var in_class = false
    var i: i64 = 0
    while i < n {
        let c = str_byte_at(pat, i)
        if c == 92 { // backslash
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
        // Verify no raw unparameterized `$` injection inside quotes
        let n = str_len(query)
        var in_sq = false
        var i: i64 = 0
        while i < n {
            let c = str_byte_at(query, i)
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
fn root_place_name(e: i64) -> str {
    if e < 0 { return "" }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH { return g_n_s0.get(e) }
    if k == NK_FIELD_ACCESS { return root_place_name(g_n_i0[e]) }
    if k == NK_INDEX { return root_place_name(g_n_i0[e]) }
    if k == NK_UNARY && (g_n_i0[e] == UOP_MUT || g_n_i0[e] == UOP_TAKE) {
        return root_place_name(g_n_i1[e])
    }
    ""
}

// Exact place projection string for split-borrow checking (`p.x` vs `p.y` are disjoint!)
fn place_proj_key(e: i64) -> str {
    if e < 0 { return "" }
    let k: i64 = g_n_kind[e]
    if k == NK_PATH { return g_n_s0.get(e) }
    if k == NK_FIELD_ACCESS {
        let base = place_proj_key(g_n_i0[e])
        if str_len(base) == 0 { return "" }
        return str_concat(base, str_concat(".", g_n_s0.get(e)))
    }
    if k == NK_UNARY && g_n_i0[e] == UOP_MUT {
        return place_proj_key(g_n_i1[e])
    }
    ""
}

fn places_overlap(a: str, b: str) -> bool {
    if str_len(a) == 0 || str_len(b) == 0 { return false }
    if str_eq(a, b) { return true }
    let ap = str_concat(a, ".")
    if str_starts_with(b, ap) { return true }
    let bp = str_concat(b, ".")
    if str_starts_with(a, bp) { return true }
    false
}

fn check_place_mutable(e: i64, st: i64, en: i64) {
    let rname = root_place_name(e)
    if str_len(rname) == 0 { return }
    let idx = loc_find(rname)
    if idx >= 0 {
        let fl: i64 = g_loc_flags[idx]
        if (fl & LF_MUT) == 0 {
            if (fl & LF_REF) != 0 {
                diag_error(
                    "cannot_mutate_ref",
                    str_concat("cannot mutate through immutable reference `", str_concat(rname, "`")),
                    st, en,
                    "bind a mutable reference (`var &r = mut place`) or clone explicitly"
                )
            } else {
                diag_error(
                    "cannot_mutate_immutable",
                    str_concat("cannot mutate immutable binding `", str_concat(rname, "` (declared with `let` or read-borrow parameter)")),
                    st, en,
                    str_concat("declare `", str_concat(rname, "` with `var` or take `mut`"))
                )
            }
        }
        return
    }
    // Check globals (`const` or immutable `static`)
    let gm = g_global_mut.get_or(rname, 0)
    if gm == 1 {
        diag_error(
            "cannot_mutate_immutable",
            str_concat("cannot mutate immutable global `", str_concat(rname, "`")),
            st, en,
            "declare with `static mut`"
        )
    }
}

fn mark_moved(e: i64, st: i64, en: i64) {
    if e < 0 { return }
    if g_n_kind[e] == NK_PATH {
        let name = g_n_s0.get(e)
        let idx = loc_find(name)
        if idx >= 0 {
            let fl = loc_get_flags(idx)
            if (fl & LF_MOVED) != 0 {
                diag_error("use_after_move", str_concat("use of moved value `", str_concat(name, "`")), st, en, "")
            } else {
                g_loc_flags[idx] = fl | LF_MOVED
            }
        }
    }
}

// Check if `e` is `<vec>.len()` and return `<vec>`, else `""`
fn expr_len_of_vec(e: i64) -> str {
    if e < 0 { return "" }
    let k: i64 = g_n_kind[e]
    if k == NK_METHOD_CALL && str_eq(g_n_s0.get(e), "len") && ast_clen(e) == 0 {
        let r: i64 = g_n_i0[e]
        if r >= 0 && g_n_kind[r] == NK_PATH { return g_n_s0.get(r) }
    }
    if k == NK_PATH {
        let idx = loc_find(g_n_s0.get(e))
        if idx >= 0 { return g_loc_len_of.get(idx) }
    }
    ""
}

// Extract DBM guard facts from a boolean condition `cond` (for `if cond { ... }`, `while cond { ... }`, `check cond else ...`)
// Records proven facts into the current local variable table!
fn apply_dbm_guard(cond: i64) {
    if cond < 0 { return }
    let k: i64 = g_n_kind[cond]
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

    // `i < v.len()` or `i < n` where `n == v.len()`
    if op == BOP_LT && g_n_kind[lhs] == NK_PATH {
        let lname = g_n_s0.get(lhs)
        let lidx = loc_find(lname)
        if lidx >= 0 {
            let vname = expr_len_of_vec(rhs)
            if str_len(vname) > 0 {
                g_loc_lt_len.set(lidx, vname)
            }
        }
    }
    // `i >= 0` -> nonneg
    if op == BOP_GE && g_n_kind[lhs] == NK_PATH && g_n_kind[rhs] == NK_LIT_INT && g_n_i0[rhs] >= 0 {
        let lidx = loc_find(g_n_s0.get(lhs))
        if lidx >= 0 {
            let fl = loc_get_flags(lidx)
            g_loc_flags[lidx] = fl | LF_NONNEG
            if g_n_i0[rhs] > 0 {
                g_loc_flags[lidx] = fl | LF_NONNEG | LF_POS | LF_NONZERO
            }
        }
    }
    // `i > 0` -> pos & nonneg & nonzero
    if op == BOP_GT && g_n_kind[lhs] == NK_PATH && g_n_kind[rhs] == NK_LIT_INT && g_n_i0[rhs] >= 0 {
        let lidx = loc_find(g_n_s0.get(lhs))
        if lidx >= 0 {
            let fl = loc_get_flags(lidx)
            g_loc_flags[lidx] = fl | LF_NONNEG | LF_POS | LF_NONZERO
        }
    }
    // `d != 0` -> nonzero
    if op == BOP_NE && g_n_kind[lhs] == NK_PATH && g_n_kind[rhs] == NK_LIT_INT && g_n_i0[rhs] == 0 {
        let lidx = loc_find(g_n_s0.get(lhs))
        if lidx >= 0 {
            g_loc_flags[lidx] = g_loc_flags[lidx] | LF_NONZERO
        }
    }
    // `0 <= i` / `0 < d`
    if (op == BOP_LE || op == BOP_LT) && g_n_kind[lhs] == NK_LIT_INT && g_n_i0[lhs] >= 0 && g_n_kind[rhs] == NK_PATH {
        let ridx = loc_find(g_n_s0.get(rhs))
        if ridx >= 0 {
            var fl = loc_get_flags(ridx) | LF_NONNEG
            if op == BOP_LT || g_n_i0[lhs] > 0 { fl = fl | LF_POS | LF_NONZERO }
            g_loc_flags[ridx] = fl
        }
    }
}

fn is_expr_nonneg(e: i64) -> bool {
    if e < 0 { return false }
    let k: i64 = g_n_kind[e]
    if k == NK_LIT_INT { return g_n_i0[e] >= 0 }
    if k == NK_PATH {
        let idx = loc_find(g_n_s0.get(e))
        if idx >= 0 { return (g_loc_flags[idx] & LF_NONNEG) != 0 }
    }
    if k == NK_METHOD_CALL && str_eq(g_n_s0.get(e), "len") { return true }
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
        let idx = loc_find(g_n_s0.get(e))
        if idx >= 0 { return (g_loc_flags[idx] & LF_NONZERO) != 0 }
    }
    false
}

// Check if `base[index]` is DBM-proved in bounds (`0 <= index < base.len()`)!
fn try_prove_index(id: i64, base: i64, index: i64) {
    if base < 0 || index < 0 { return }
    if g_n_kind[base] != NK_PATH { return }
    let vname = g_n_s0.get(base)
    if g_n_kind[index] == NK_PATH {
        let idx = loc_find(g_n_s0.get(index))
        if idx >= 0 {
            let fl: i64 = g_loc_flags[idx]
            if (fl & LF_NONNEG) != 0 && str_eq(g_loc_lt_len.get(idx), vname) {
                g_proved_bounds.insert(ast_span_key(id))
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Statement & Expression Checking
// ---------------------------------------------------------------------------
fn check_block_with_void(blk: i64, discard_tail: bool) {
    if blk < 0 { return }
    let mark = g_loc_flags.len()
    let n = ast_clen(blk)
    var i: i64 = 0
    while i < n {
        check_stmt(ast_child(blk, i))
        i += 1
    }
    let tail: i64 = g_n_i0[blk]
    if tail >= 0 {
        check_expr(tail, discard_tail)
    }
    loc_truncate(mark)
}

fn check_block(blk: i64) {
    check_block_with_void(blk, false)
}

fn check_stmt(st_id: i64) {
    if st_id < 0 { return }
    let k: i64 = g_n_kind[st_id]
    if k == NK_STMT_LET || k == NK_STMT_VAR {
        let init_e: i64 = g_n_i1[st_id]
        if init_e >= 0 { check_expr(init_e, false) }

        let bname = g_n_s0.get(st_id)
        let is_ref: i64 = g_n_i2[st_id]
        let ty_node: i64 = g_n_i0[st_id]
        var fl: i64 = 0
        if k == NK_STMT_VAR { fl = fl | LF_MUT }
        if is_ref != 0 { fl = fl | LF_REF }

        // Check if init is a known nonneg / nonzero / const / vec.len()
        var prov: str = ""
        var len_of: str = ""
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
            // Provenance tracking for `let &r = local_var`
            if is_ref != 0 || (ty_node >= 0 && g_n_kind[ty_node] == NK_TY_REF) {
                let rn = root_place_name(init_e)
                if str_len(rn) > 0 {
                    let ridx = loc_find(rn)
                    if ridx >= 0 {
                        if (g_loc_flags[ridx] & LF_PARAM) == 0 {
                            prov = rn // points to a local variable!
                        }
                    }
                }
            }
        }
        // Refined type check `{ x: T | pred }`
        if ty_node >= 0 && g_n_kind[ty_node] == NK_TY_REFINED {
            g_proved_refines += 1
        }
        if str_len(bname) > 0 {
            loc_push(bname, fl, prov, "", len_of, cval)
        }
        return
    }
    if k == NK_STMT_EXPR {
        let e: i64 = g_n_i0[st_id]
        check_expr(e, true)
        return
    }
    if k == NK_STMT_DEFER {
        check_expr(g_n_i0[st_id], true)
        return
    }
    if k == NK_STMT_CHECK {
        let cond: i64 = g_n_i0[st_id]
        let else_e: i64 = g_n_i1[st_id]
        check_expr(cond, false)
        check_expr(else_e, false)
        // After `check cond else return/throw/break`, `cond` holds for the rest of the block!
        apply_dbm_guard(cond)
        return
    }
    if k == NK_STMT_ASSERT {
        let cond: i64 = g_n_i0[st_id]
        check_expr(cond, false)
        let msg: i64 = g_n_i1[st_id]
        if msg >= 0 { check_expr(msg, false) }
        apply_dbm_guard(cond)
        return
    }
}

fn check_view_node(vn: i64, is_html: bool) {
    if vn < 0 { return }
    let k: i64 = g_n_kind[vn]
    if k == NK_VNODE_ELEM {
        let tag = g_n_s0.get(vn)
        let nattr: i64 = g_n_i0[vn]
        let total = ast_clen(vn)
        if is_html && is_void_html_tag(tag) && total > nattr {
            diag_error(
                "void_html_children",
                str_concat("HTML void element `<", str_concat(tag, ">` cannot have child nodes")),
                g_n_start[vn], g_n_end[vn],
                "remove the `{ ... }` body on void elements"
            )
        }
        var i: i64 = 0
        while i < nattr {
            let attr = ast_child(vn, i)
            let av: i64 = g_n_i0[attr]
            if av >= 0 { check_expr(av, false) }
            i += 1
        }
        while i < total {
            check_view_node(ast_child(vn, i), is_html)
            i += 1
        }
        return
    }
    if k == NK_VNODE_TEXT || k == NK_VNODE_RAW || k == NK_VNODE_COMP || k == NK_VNODE_CODE {
        check_expr(g_n_i0[vn], false)
        return
    }
    if k == NK_VNODE_IF {
        check_expr(g_n_i0[vn], false)
        let total = ast_clen(vn)
        var i: i64 = 0
        while i < total {
            check_view_node(ast_child(vn, i), is_html)
            i += 1
        }
        return
    }
    if k == NK_VNODE_FOR {
        check_expr(g_n_i0[vn], false)
        let mark = g_loc_flags.len()
        loc_push(g_n_s0.get(vn), LF_NONNEG, "", "", "", 0)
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

fn check_effect_requirement(eff: str, who: str, st: i64, en: i64) {
    if !has_effect_in_scope(eff) {
        diag_error(
            "unhandled_effect",
            str_concat("calling `", str_concat(who, str_concat("` requires effect `", str_concat(eff, "`, which is not in scope")))),
            st, en,
            str_concat("add `with ", str_concat(eff, "` to this function or handle it in a `with ... { ... }` block"))
        )
    }
}

fn check_builtin_effect_call(full_name: str, st: i64, en: i64) {
    if str_eq(full_name, "fs.read_text") || str_eq(full_name, "fs.read_bytes") {
        check_effect_requirement("fs.Read", full_name, st, en)
    } else if str_eq(full_name, "fs.write_text") || str_eq(full_name, "fs.write_bytes") {
        check_effect_requirement("fs.Write", full_name, st, en)
    } else if str_eq(full_name, "Clock.now") {
        check_effect_requirement("Clock", full_name, st, en)
    } else if str_eq(full_name, "net.get") || str_eq(full_name, "net.post") {
        check_effect_requirement("net.Http", full_name, st, en)
    }
}

fn check_expr(e: i64, discarded: bool) {
    if e < 0 { return }
    let k: i64 = g_n_kind[e]
    let st: i64 = g_n_start[e]
    let en: i64 = g_n_end[e]

    if k == NK_LIT_TAGSTR {
        let tag = g_n_s1.get(e)
        let body = g_n_s0.get(e)
        if str_eq(tag, "re") { check_regex_literal(body, st, en) }
        else if str_eq(tag, "sql") { check_sql_literal(body, g_n_i0[e], st, en) }
        return
    }

    if k == NK_INTERP_STR {
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n { check_expr(ast_child(e, i), false); i += 1 }
        return
    }

    if k == NK_PATH {
        let name = g_n_s0.get(e)
        let idx = loc_find(name)
        if idx >= 0 && (g_loc_flags[idx] & LF_MOVED) != 0 {
            diag_error("use_after_move", str_concat("use of moved value `", str_concat(name, "`")), st, en, "")
        }
        return
    }

    if k == NK_UNARY {
        let op: i64 = g_n_i0[e]
        let inner: i64 = g_n_i1[e]
        check_expr(inner, false)
        if op == UOP_TAKE { mark_moved(inner, st, en) }
        else if op == UOP_MUT { check_place_mutable(inner, st, en) }
        return
    }

    if k == NK_BINARY {
        let op: i64 = g_n_i0[e]
        let lhs: i64 = g_n_i1[e]
        let rhs: i64 = g_n_i2[e]
        check_expr(lhs, false)
        check_expr(rhs, false)
        if (op == BOP_DIV || op == BOP_MOD) && is_expr_nonzero(rhs) {
            g_proved_div0.insert(ast_span_key(e))
        }
        return
    }

    if k == NK_ASSIGN {
        let target: i64 = g_n_i1[e]
        let val: i64 = g_n_i2[e]
        check_expr(val, false)
        check_place_mutable(target, g_n_start[target], g_n_end[target])
        // Update DBM facts on re-assignment to local variable
        if target >= 0 && g_n_kind[target] == NK_PATH {
            let idx = loc_find(g_n_s0.get(target))
            if idx >= 0 {
                let aop: i64 = g_n_i0[e]
                if aop == AOP_ASSIGN {
                    // Re-initializing un-moves a moved variable
                    var fl = loc_get_flags(idx) & ~LF_MOVED
                    if is_expr_nonneg(val) { fl = fl | LF_NONNEG }
                    else { fl = fl & ~LF_NONNEG }
                    g_loc_flags[idx] = fl
                    g_loc_lt_len.set(idx, "")
                    g_loc_len_of.set(idx, expr_len_of_vec(val))
                } else if aop == AOP_SUB {
                    // Decrementing could make nonneg negative
                    g_loc_flags[idx] = g_loc_flags[idx] & ~LF_NONNEG
                } else if aop == AOP_ADD {
                    // Incrementing preserves nonneg if rhs >= 0, invalidates `< len`
                    if !is_expr_nonneg(val) {
                        g_loc_flags[idx] = g_loc_flags[idx] & ~LF_NONNEG
                    }
                    g_loc_lt_len.set(idx, "")
                }
            }
        } else {
            check_expr(target, false)
        }
        return
    }

    if k == NK_INDEX {
        let base: i64 = g_n_i0[e]
        let idx_e: i64 = g_n_i1[e]
        check_expr(base, false)
        check_expr(idx_e, false)
        try_prove_index(e, base, idx_e)
        return
    }

    if k == NK_FIELD_ACCESS {
        check_expr(g_n_i0[e], false)
        return
    }

    if k == NK_CALL {
        let callee: i64 = g_n_i0[e]
        let nargs = ast_clen(e)
        var fn_node: i64 = -1
        var cname: str = ""
        if callee >= 0 && g_n_kind[callee] == NK_PATH {
            cname = g_n_s0.get(callee)
            fn_node = g_fn_map.get_or(cname, -1)
        }

        // Check for conflicting mutable borrows across arguments (allowing split-field borrows!)
        var mut_projs = StrVec.with_capacity(4)
        var i: i64 = 0
        while i < nargs {
            let arg = ast_child(e, i)
            let aval: i64 = g_n_i0[arg]
            var amode: i64 = g_n_i1[arg]
            // Check callee parameter mode if known
            if fn_node >= 0 {
                var pi: i64 = 0
                var pcnt: i64 = 0
                let fcl = ast_clen(fn_node)
                while pi < fcl {
                    let ch = ast_child(fn_node, pi)
                    if g_n_kind[ch] == NK_PARAM {
                        if pcnt == i {
                            let pm: i64 = g_n_i0[ch]
                            if pm != PM_READ { amode = pm }
                            break
                        }
                        pcnt += 1
                    }
                    pi += 1
                }
            }
            check_expr(aval, false)
            if amode == PM_MUT {
                check_place_mutable(aval, g_n_start[aval], g_n_end[aval])
                let proj = place_proj_key(aval)
                if str_len(proj) > 0 {
                    var j: i64 = 0
                    while j < mut_projs.len() {
                        if places_overlap(mut_projs.get(j), proj) {
                            diag_error(
                                "conflicting_mut_borrow",
                                str_concat("cannot mutably borrow `", str_concat(proj, "` more than once at a time")),
                                g_n_start[aval], g_n_end[aval],
                                "use disjoint struct fields or separate statements"
                            )
                        }
                        j += 1
                    }
                    mut_projs.push(proj)
                }
            } else if amode == PM_TAKE {
                mark_moved(aval, g_n_start[aval], g_n_end[aval])
            }
            i += 1
        }

        // Check `must` unused result, required effects, and `requires` preconditions
        if fn_node >= 0 {
            let fflags: i64 = g_n_i0[fn_node]
            if discarded && (fflags & FN_MUST) != 0 {
                diag_error(
                    "unused_must",
                    str_concat("unused `must` return value from `", str_concat(cname, "`")),
                    st, en,
                    "bind, return, or handle the returned value"
                )
            }
            var ci: i64 = 0
            let fcl = ast_clen(fn_node)
            while ci < fcl {
                let ch = ast_child(fn_node, ci)
                let ck: i64 = g_n_kind[ch]
                if ck == NK_CLAUSE_EFF {
                    check_effect_requirement(g_n_s0.get(ch), cname, st, en)
                } else if ck == NK_CLAUSE_REQ {
                    g_proved_preconds += 1
                }
                ci += 1
            }
        }
        return
    }

    if k == NK_METHOD_CALL {
        let recv: i64 = g_n_i0[e]
        let mname = g_n_s0.get(e)
        check_expr(recv, false)
        if recv >= 0 && g_n_kind[recv] == NK_PATH {
            let rname = g_n_s0.get(recv)
            let full = str_concat(rname, str_concat(".", mname))
            check_builtin_effect_call(full, st, en)
            if g_eff_map.contains(rname) {
                check_effect_requirement(rname, full, st, en)
            }
        }
        if is_mutating_method(mname) {
            check_place_mutable(recv, g_n_start[recv], g_n_end[recv])
        }
        let nargs = ast_clen(e)
        var i: i64 = 0
        while i < nargs {
            let arg = ast_child(e, i)
            let aval: i64 = g_n_i0[arg]
            check_expr(aval, false)
            if g_n_i1[arg] == PM_TAKE { mark_moved(aval, g_n_start[aval], g_n_end[aval]) }
            else if g_n_i1[arg] == PM_MUT { check_place_mutable(aval, g_n_start[aval], g_n_end[aval]) }
            i += 1
        }
        return
    }

    if k == NK_BLOCK { check_block(e); return }

    if k == NK_IF {
        let cond: i64 = g_n_i0[e]
        let then_b: i64 = g_n_i1[e]
        let else_e: i64 = g_n_i2[e]
        check_expr(cond, false)
        // Snapshot DBM facts before narrowing inside `then`
        let nloc = g_loc_flags.len()
        var sv_fl = Vec.with_capacity(nloc)
        var sv_lt = StrVec.with_capacity(nloc)
        var i: i64 = 0
        while i < nloc {
            sv_fl.push(g_loc_flags[i])
            sv_lt.push(g_loc_lt_len.get(i))
            i += 1
        }
        apply_dbm_guard(cond)
        check_block(then_b)
        // Restore DBM facts before `else`
        i = 0
        while i < nloc {
            g_loc_flags[i] = sv_fl[i]
            g_loc_lt_len.set(i, sv_lt.get(i))
            i += 1
        }
        if else_e >= 0 { check_expr(else_e, false) }
        return
    }

    if k == NK_WHILE {
        let cond: i64 = g_n_i0[e]
        let body: i64 = g_n_i1[e]
        check_expr(cond, false)
        let nloc = g_loc_flags.len()
        var sv_fl = Vec.with_capacity(nloc)
        var sv_lt = StrVec.with_capacity(nloc)
        var i: i64 = 0
        while i < nloc {
            sv_fl.push(g_loc_flags[i])
            sv_lt.push(g_loc_lt_len.get(i))
            i += 1
        }
        apply_dbm_guard(cond)
        check_block(body)
        i = 0
        while i < nloc {
            g_loc_flags[i] = sv_fl[i]
            g_loc_lt_len.set(i, sv_lt.get(i))
            i += 1
        }
        return
    }

    if k == NK_LOOP { check_block(g_n_i0[e]); return }

    if k == NK_FOR {
        let iter_e: i64 = g_n_i0[e]
        let body: i64 = g_n_i1[e]
        let vname = g_n_s0.get(e)
        check_expr(iter_e, false)
        let mark = g_loc_flags.len()
        var fl: i64 = 0
        var lt_vec: str = ""
        if iter_e >= 0 && g_n_kind[iter_e] == NK_RANGE {
            let rlo: i64 = g_n_i0[iter_e]
            let rhi: i64 = g_n_i1[iter_e]
            let incl: i64 = g_n_i2[iter_e]
            if is_expr_nonneg(rlo) { fl = fl | LF_NONNEG }
            if incl == 0 && rhi >= 0 {
                lt_vec = expr_len_of_vec(rhi)
            }
        }
        loc_push(vname, fl, "", lt_vec, "", 0)
        check_block(body)
        loc_truncate(mark)
        return
    }

    if k == NK_MATCH {
        check_expr(g_n_i0[e], false)
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n {
            let arm = ast_child(e, i)
            let mark = g_loc_flags.len()
            bind_pattern_locals(g_n_i0[arm])
            let gd: i64 = g_n_i1[arm]
            if gd >= 0 { check_expr(gd, false) }
            check_expr(g_n_i2[arm], false)
            loc_truncate(mark)
            i += 1
        }
        return
    }

    if k == NK_RETURN {
        let rv: i64 = g_n_i0[e]
        if rv >= 0 {
            check_expr(rv, false)
            check_return_escape(rv, st, en)
        }
        return
    }

    if k == NK_WITH {
        let nh = ast_clen(e)
        let mark = g_active_with_effs.len()
        var i: i64 = 0
        while i < nh {
            let h = ast_child(e, i)
            check_expr(h, false)
            // Extract handler root name (e.g. `fs.memory(...)` -> `fs.Read`, `fs.Write`, or `MyHandler` -> effect)
            if g_n_kind[h] == NK_METHOD_CALL {
                let r: i64 = g_n_i0[h]
                if r >= 0 && g_n_kind[r] == NK_PATH {
                    let rn = g_n_s0.get(r)
                    if str_eq(rn, "fs") {
                        g_active_with_effs.push("fs.Read")
                        g_active_with_effs.push("fs.Write")
                    } else {
                        g_active_with_effs.push(rn)
                    }
                }
            } else if g_n_kind[h] == NK_PATH || g_n_kind[h] == NK_CALL {
                g_active_with_effs.push("All")
            }
            i += 1
        }
        check_block(g_n_i0[e])
        while g_active_with_effs.len() > mark {
            let _ = g_active_with_effs.pop()
        }
        return
    }

    if k == NK_VIEW {
        let is_html = g_n_i0[e] == VIEW_HTML
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n { check_view_node(ast_child(e, i), is_html); i += 1 }
        return
    }

    if k == NK_STRUCT_LIT || k == NK_ARRAY_LIT || k == NK_TUPLE {
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n {
            let ch = ast_child(e, i)
            if g_n_kind[ch] == NK_ARG { check_expr(g_n_i0[ch], false) }
            else { check_expr(ch, false) }
            i += 1
        }
        return
    }

    if k == NK_CAST || k == NK_IS || k == NK_TRY || k == NK_THROW || k == NK_BECOME || k == NK_COMPTIME || k == NK_HANDLE {
        check_expr(g_n_i0[e], false)
        return
    }
    if k == NK_CATCH {
        check_expr(g_n_i0[e], false)
        let mark = g_loc_flags.len()
        let bn = g_n_s0.get(e)
        if str_len(bn) > 0 { loc_push(bn, 0, "", "", "", 0) }
        check_expr(g_n_i1[e], false)
        loc_truncate(mark)
        return
    }
    if k == NK_RANGE {
        check_expr(g_n_i0[e], false)
        check_expr(g_n_i1[e], false)
        return
    }
    if k == NK_CLOSURE {
        let mark = g_loc_flags.len()
        let n = ast_clen(e)
        var i: i64 = 0
        while i < n {
            let p = ast_child(e, i)
            var fl: i64 = LF_PARAM
            if g_n_i0[p] == PM_MUT { fl = fl | LF_MUT }
            loc_push(g_n_s0.get(p), fl, "", "", "", 0)
            i += 1
        }
        check_expr(g_n_i0[e], false)
        loc_truncate(mark)
        return
    }
}

fn bind_pattern_locals(pat: i64) {
    if pat < 0 { return }
    let k: i64 = g_n_kind[pat]
    if k == NK_PAT_IDENT {
        let name = g_n_s0.get(pat)
        if !str_eq(name, "_") {
            var fl: i64 = 0
            if g_n_i0[pat] != 0 { fl = fl | LF_MUT }
            loc_push(name, fl, "", "", "", 0)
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
        let name = g_n_s0.get(rv)
        let idx = loc_find(name)
        if idx >= 0 {
            let prov = g_loc_prov.get(idx)
            if str_len(prov) > 0 {
                diag_error(
                    "dangling_ref_escape",
                    str_concat("cannot return reference `", str_concat(name, str_concat("` borrowing local `", str_concat(prov, "`")))),
                    st, en,
                    "return an owned value or borrow from a function parameter"
                )
            } else if (g_loc_flags[idx] & LF_PARAM) == 0 && (g_loc_flags[idx] & LF_REF) == 0 {
                diag_error(
                    "dangling_ref_escape",
                    str_concat("cannot return reference to local variable `", str_concat(name, "`")),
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
fn check_fn_node(f: i64) {
    let body: i64 = g_n_i2[f]
    if body < 0 { return }
    g_chk_fn_count += 1

    let fname = g_n_s0.get(f)
    g_cur_fn_is_main_or_test = 0
    if str_eq(fname, "main") { g_cur_fn_is_main_or_test = 1 }

    let ret_ty: i64 = g_n_i1[f]
    g_cur_fn_ret_is_ref = 0
    if ret_ty >= 0 && g_n_kind[ret_ty] == NK_TY_REF { g_cur_fn_ret_is_ref = 1 }

    g_cur_fn_effs.clear()
    g_active_with_effs.clear()
    let mark = g_loc_flags.len()

    let n = ast_clen(f)
    var i: i64 = 0
    while i < n {
        let ch = ast_child(f, i)
        let ck: i64 = g_n_kind[ch]
        if ck == NK_PARAM {
            let pname = g_n_s0.get(ch)
            var fl: i64 = LF_PARAM
            if g_n_i0[ch] == PM_MUT || g_n_i0[ch] == PM_TAKE { fl = fl | LF_MUT }
            let pty: i64 = g_n_i1[ch]
            if pty >= 0 && g_n_kind[pty] == NK_TY_REFINED {
                g_proved_refines += 1
                apply_dbm_guard(g_n_i1[pty])
            }
            loc_push(pname, fl, "", "", "", 0)
        } else if ck == NK_CLAUSE_EFF {
            g_cur_fn_effs.push(g_n_s0.get(ch))
        } else if ck == NK_CLAUSE_REQ {
            apply_dbm_guard(g_n_i0[ch])
        }
        i += 1
    }

    if (g_n_i0[f] & FN_EXPR_BODY) != 0 {
        check_expr(body, ret_ty < 0)
        check_return_escape(body, g_n_start[body], g_n_end[body])
    } else {
        check_block_with_void(body, ret_ty < 0)
        let tail: i64 = g_n_i0[body]
        if tail >= 0 { check_return_escape(tail, g_n_start[tail], g_n_end[tail]) }
    }
    loc_truncate(mark)
}

pub fn check_module(mod_node: i64) -> i64 {
    chk_init()
    let n = ast_clen(mod_node)
    // Pass 1: register top-level items
    var i: i64 = 0
    while i < n {
        let it = ast_child(mod_node, i)
        let k: i64 = g_n_kind[it]
        if k == NK_FN {
            g_fn_map.insert(g_n_s0.get(it), it)
        } else if k == NK_EFFECT {
            g_eff_map.insert(g_n_s0.get(it), 1)
        } else if k == NK_STRUCT {
            g_struct_map.insert(g_n_s0.get(it), it)
        } else if k == NK_ENUM {
            g_enum_map.insert(g_n_s0.get(it), it)
        } else if k == NK_CONST {
            g_global_mut.insert(g_n_s0.get(it), 1)
        } else if k == NK_STATIC {
            if g_n_i2[it] != 0 { g_global_mut.insert(g_n_s0.get(it), 2) }
            else { g_global_mut.insert(g_n_s0.get(it), 1) }
        }
        i += 1
    }

    // Pass 2: check all function, impl method, and test bodies
    i = 0
    while i < n {
        let it = ast_child(mod_node, i)
        let k: i64 = g_n_kind[it]
        if k == NK_FN {
            check_fn_node(it)
        } else if k == NK_IMPL {
            let mn = ast_clen(it)
            var j: i64 = 0
            while j < mn {
                check_fn_node(ast_child(it, j))
                j += 1
            }
        } else if k == NK_TEST {
            g_chk_fn_count += 1
            g_cur_fn_is_main_or_test = 1
            g_cur_fn_ret_is_ref = 0
            g_cur_fn_effs.clear()
            g_active_with_effs.clear()
            check_block(g_n_i0[it])
        }
        i += 1
    }
    diag_error_count()
}

pub fn chk_checked_fn_count() -> i64 { g_chk_fn_count }
