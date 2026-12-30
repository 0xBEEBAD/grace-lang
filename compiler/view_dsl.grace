// compiler/view_dsl.grace — Compile-Time Unified View DSL Lowering (`html { ... }` & `ui { ... }`).
//
// Lowers declarative `html { ... }` AST subtrees into coalesced static HTML byte runs +
// auto-XSS-escaped dynamic interpolations + `island` -> `<grace-island>` desugaring +
// `@code(...)` syntax highlighting. Pure-static `html { ... }` folds at compile time
// into a single zero-allocation `.rodata` string literal!

use std.str
use compiler.ast.*

// Lowered HTML op kinds
pub const HOP_STATIC: i64       = 1  // s0=literal html bytes
pub const HOP_DYN_TEXT: i64     = 2  // expr=expr_id
pub const HOP_DYN_ATTR: i64     = 3  // expr=expr_id, s0=attr_name, s1=static_prefix
pub const HOP_RAW: i64          = 4  // expr=expr_id
pub const HOP_CODE_GRACE: i64   = 5  // expr=expr_id
pub const HOP_IF_BEGIN: i64     = 6  // expr=cond_expr_id
pub const HOP_IF_ELSE: i64      = 7
pub const HOP_IF_END: i64       = 8
pub const HOP_FOR_BEGIN: i64    = 9  // s0=var_name, expr=iter_expr_id
pub const HOP_FOR_END: i64      = 10
pub const HOP_STMT: i64         = 11 // expr=stmt_node_id

pub fn is_void_html_tag(tag: str) -> bool {
    str.eq(tag, "area") || str.eq(tag, "base") || str.eq(tag, "br") ||
        str.eq(tag, "col") || str.eq(tag, "embed") || str.eq(tag, "hr") ||
        str.eq(tag, "img") || str.eq(tag, "input") || str.eq(tag, "link") ||
        str.eq(tag, "meta") || str.eq(tag, "param") || str.eq(tag, "source") ||
        str.eq(tag, "track") || str.eq(tag, "wbr")
}

pub fn html_escape_into(mut sb: StringBuilder, s: str) {
    let n = str.len(s)
    var i: i64 = 0
    while i < n {
        let c = str.byte_at(s, i)
        if c == 38 { sb.push_str("&amp;") }       // &
        else if c == 60 { sb.push_str("&lt;") }   // <
        else if c == 62 { sb.push_str("&gt;") }   // >
        else if c == 34 { sb.push_str("&quot;") } // "
        else if c == 39 { sb.push_str("&#39;") }  // '
        else { sb.push_byte(c) }
        i += 1
    }
}

fn map_island_attr(name: str) -> str {
    if str.eq(name, "name") { return "data-island" }
    if str.eq(name, "wasm") { return "data-wasm" }
    if str.eq(name, "trigger") { return "data-trigger" }
    if str.eq(name, "props") { return "data-props" }
    str.concat(name, "")
}

// Lowered HTML op pools (reset per `html { ... }` expression)
pub static mut g_hop_kind: Vec    = 0
pub static mut g_hop_expr: Vec    = 0
pub static mut g_hop_s0: StrVec   = 0
pub static mut g_hop_s1: StrVec   = 0
pub static mut g_hop_inited: i64  = 0

pub fn hop_init() {
    if g_hop_inited == 1 {
        g_hop_kind.clear()
        g_hop_expr.clear()
        g_hop_s0.clear()
        g_hop_s1.clear()
        return
    }
    g_hop_kind = Vec.with_capacity(256)
    g_hop_expr = Vec.with_capacity(256)
    g_hop_s0   = StrVec.with_capacity(256)
    g_hop_s1   = StrVec.with_capacity(256)
    g_hop_inited = 1
}

fn hop_flush(mut sb: StringBuilder) {
    if sb.len() > 0 {
        let chunk = sb.finish()
        sb.clear()
        g_hop_kind.push(HOP_STATIC)
        g_hop_expr.push(-1)
        g_hop_s0.push(chunk)
        g_hop_s1.push("")
    }
}

fn hop_emit(kind: i64, expr_id: i64, s0: str, s1: str) {
    g_hop_kind.push(kind)
    g_hop_expr.push(expr_id)
    g_hop_s0.push(s0)
    g_hop_s1.push(s1)
}

fn try_static_lit(e: i64, mut sb: StringBuilder, is_attr: bool) -> bool {
    let ek = g_n_kind[e]
    if ek == NK_LIT_STR || ek == NK_LIT_CSTR {
        html_escape_into(sb, g_n_s0.get(e))
        return true
    }
    if ek == NK_LIT_INT {
        sb.push_i64(g_n_i0[e])
        return true
    }
    if ek == NK_LIT_FLOAT {
        sb.push_str(g_n_s0.get(e))
        return true
    }
    if ek == NK_LIT_BOOL && !is_attr {
        if g_n_i0[e] != 0 { sb.push_str("true") } else { sb.push_str("false") }
        return true
    }
    if ek == NK_UNARY && g_n_i0[e] == UOP_NEG {
        let inner = g_n_i1[e]
        if g_n_kind[inner] == NK_LIT_INT {
            sb.push_i64(0 - g_n_i0[inner])
            return true
        }
    }
    false
}

fn lower_vnode(vn: i64, mut sb: StringBuilder) {
    let k = g_n_kind[vn]
    if k == NK_VNODE_ELEM {
        let raw_tag = g_n_s0.get(vn)
        let is_island = str.eq(raw_tag, "island")
        var tag: str = raw_tag
        if is_island { tag = "grace-island" }
        let elem_id = g_n_s1.get(vn)
        let nattr: i64 = g_n_i0[vn]
        let cls_node: i64 = g_n_i1[vn]
        let total_kids = ast_clen(vn)

        sb.push_byte(60) // <
        sb.push_str(tag)

        if str.len(elem_id) > 0 {
            sb.push_str(" id=\"")
            html_escape_into(sb, elem_id)
            sb.push_byte(34)
        }

        // Collect shorthand `.a.b` classes + explicit `class:` attr
        var cls_sb = StringBuilder.with_capacity(64)
        if cls_node >= 0 {
            let cs = g_n_s0.get(cls_node)
            if str.len(cs) > 0 { cls_sb.push_str(cs) }
        }
        var dyn_class_expr: i64 = -1
        var has_trigger = false
        var ai: i64 = 0
        while ai < nattr {
            let attr = ast_child(vn, ai)
            let raw_an = g_n_s0.get(attr)
            var an: str = raw_an
            if is_island { an = map_island_attr(raw_an) }
            if str.eq(an, "data-trigger") { has_trigger = true }
            if str.eq(an, "class") {
                let av: i64 = g_n_i0[attr]
                if av >= 0 {
                    if g_n_kind[av] == NK_LIT_STR {
                        let s = g_n_s0.get(av)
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
            hop_flush(sb)
            hop_emit(HOP_DYN_ATTR, dyn_class_expr, "class", static_cls)
        } else if str.len(static_cls) > 0 {
            sb.push_str(" class=\"")
            html_escape_into(sb, static_cls)
            sb.push_byte(34)
        }

        // Emit remaining attributes
        ai = 0
        while ai < nattr {
            let attr = ast_child(vn, ai)
            let raw_an = g_n_s0.get(attr)
            var an: str = raw_an
            if is_island { an = map_island_attr(raw_an) }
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
                let s = g_n_s0.get(av)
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
                hop_flush(sb)
                hop_emit(HOP_DYN_ATTR, av, an, "")
            }
            ai += 1
        }

        if is_island && !has_trigger {
            sb.push_str(" data-trigger=\"visible\"")
        }

        sb.push_byte(62) // >
        if !is_void_html_tag(tag) {
            var ci: i64 = nattr
            while ci < total_kids {
                lower_vnode(ast_child(vn, ci), sb)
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
        if !try_static_lit(e, sb, false) {
            hop_flush(sb)
            hop_emit(HOP_DYN_TEXT, e, "", "")
        }
        return
    }

    if k == NK_VNODE_RAW || k == NK_VNODE_COMP {
        let e: i64 = g_n_i0[vn]
        if g_n_kind[e] == NK_LIT_STR || g_n_kind[e] == NK_LIT_CSTR {
            sb.push_str(g_n_s0.get(e))
        } else {
            hop_flush(sb)
            hop_emit(HOP_RAW, e, "", "")
        }
        return
    }

    if k == NK_VNODE_CODE {
        hop_flush(sb)
        hop_emit(HOP_CODE_GRACE, g_n_i0[vn], "", "")
        return
    }

    if k == NK_VNODE_IF {
        let cond: i64 = g_n_i0[vn]
        let then_n: i64 = g_n_i1[vn]
        let total = ast_clen(vn)
        hop_flush(sb)
        hop_emit(HOP_IF_BEGIN, cond, "", "")
        var i: i64 = 0
        while i < then_n {
            lower_vnode(ast_child(vn, i), sb)
            i += 1
        }
        hop_flush(sb)
        if then_n < total {
            hop_emit(HOP_IF_ELSE, -1, "", "")
            while i < total {
                lower_vnode(ast_child(vn, i), sb)
                i += 1
            }
            hop_flush(sb)
        }
        hop_emit(HOP_IF_END, -1, "", "")
        return
    }

    if k == NK_VNODE_FOR {
        let vname = g_n_s0.get(vn)
        let iter_e: i64 = g_n_i0[vn]
        let total = ast_clen(vn)
        hop_flush(sb)
        hop_emit(HOP_FOR_BEGIN, iter_e, vname, "")
        var i: i64 = 0
        while i < total {
            lower_vnode(ast_child(vn, i), sb)
            i += 1
        }
        hop_flush(sb)
        hop_emit(HOP_FOR_END, -1, "", "")
        return
    }

    if k == NK_VNODE_STMT {
        hop_flush(sb)
        hop_emit(HOP_STMT, g_n_i0[vn], "", "")
        return
    }
}

pub fn lower_html_view(view_node: i64) {
    hop_init()
    var sb = StringBuilder.with_capacity(256)
    let n = ast_clen(view_node)
    var i: i64 = 0
    while i < n {
        lower_vnode(ast_child(view_node, i), sb)
        i += 1
    }
    hop_flush(sb)
}

pub fn hop_is_pure_static() -> bool {
    let n = g_hop_kind.len()
    if n == 0 { return true }
    if n == 1 && g_hop_kind[0] == HOP_STATIC { return true }
    false
}

pub fn hop_pure_static_str() -> str {
    if g_hop_kind.len() == 0 { return "" }
    g_hop_s0.get(0)
}

pub fn hop_estimate_cap() -> i64 {
    var cap: i64 = 64
    var i: i64 = 0
    let n = g_hop_kind.len()
    while i < n {
        let k: i64 = g_hop_kind[i]
        if k == HOP_STATIC { cap += str.len(g_hop_s0.get(i)) }
        else if k == HOP_DYN_TEXT || k == HOP_DYN_ATTR { cap += 64 }
        else if k == HOP_RAW || k == HOP_CODE_GRACE { cap += 512 }
        else if k == HOP_FOR_BEGIN { cap += 512 }
        i += 1
    }
    cap
}
