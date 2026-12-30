// compiler/parser.grace — Full Recursive-Descent + Pratt Grace Parser,
// Unified View DSL (`html { ... }` & `ui { ... }`) Parser, Module Linker,
// and Compile-Time `include_str(...)` Expander.

use std.str
use std.fs
use std.sys
use std.crypto
use compiler.embedded.*
use compiler.native_target.*
use compiler.tokens.*
use compiler.lexer.*
use compiler.ast.*
use compiler.gmeta.*
use compiler.pkg.*

// Parser cursor & state
static mut g_p_pos: i64 = 0
static mut g_p_no_struct: i64 = 0
static mut g_p_no_pipe_type: i64 = 0
static mut g_p_span_base: i64 = 0
static mut g_p_cur_dir: str = ""
static mut g_p_src: str = ""
static mut g_p_has_include: i64 = 0
static mut g_p_has_view: i64 = 0
static mut g_p_has_server: i64 = 0
pub static mut g_p_has_user_effects: i64 = 0
pub static mut g_p_has_memfs: i64 = 0
static mut g_p_in_handler: i64 = 0

@inline
fn p_kind() -> i64 { g_tok_kind[g_p_pos] }
@inline
fn p_start() -> i64 { g_tok_start[g_p_pos] + g_p_span_base }
@inline
fn p_end() -> i64 { g_tok_end[g_p_pos] + g_p_span_base }
@inline
fn p_nl() -> bool { g_tok_nl[g_p_pos] != 0 }
@inline
fn p_int() -> i64 { g_tok_int[g_p_pos] }
@inline
fn p_sym() -> i64 { g_tok_sym[g_p_pos] }
@inline
fn p_tag_sym() -> i64 { g_tok_tag_sym[g_p_pos] }
fn p_text() -> str { lex_tok_str(g_p_pos) }

@inline
fn p_prev_end() -> i64 {
    if g_p_pos > 0 { return g_tok_end[g_p_pos - 1] + g_p_span_base }
    g_p_span_base
}

@inline
fn p_peek_kind(off: i64) -> i64 {
    let idx = g_p_pos + off
    let n = g_tok_kind.len()
    if idx >= n { return TK_EOF }
    g_tok_kind[idx]
}

@inline
fn p_peek_sym(off: i64) -> i64 {
    let idx = g_p_pos + off
    if idx >= g_tok_kind.len() { return 0 }
    g_tok_sym[idx]
}

@inline
fn p_at(k: i64) -> bool { g_tok_kind[g_p_pos] == k }
@inline
fn p_eof() -> bool { g_tok_kind[g_p_pos] == TK_EOF }

@inline
fn p_at_sym(sym: i64) -> bool {
    g_tok_kind[g_p_pos] == TK_IDENT && g_tok_sym[g_p_pos] == sym
}

@inline
fn p_bump() {
    if g_tok_kind[g_p_pos] != TK_EOF {
        g_p_pos += 1
    }
}

@inline
fn p_eat(k: i64) -> bool {
    if g_tok_kind[g_p_pos] == k {
        g_p_pos += 1
        return true
    }
    false
}

fn p_expect(k: i64, what: str) -> i64 {
    let sp = p_end()
    if g_tok_kind[g_p_pos] == k {
        g_p_pos += 1
        return sp
    }
    diag_error("syntax_error", str.concat("expected ", what), p_start(), p_end(), "")
    sp
}

fn p_stmt_break() -> bool {
    let k = g_tok_kind[g_p_pos]
    if k == TK_SEMI || k == TK_RBRACE || k == TK_EOF { return true }
    if g_tok_nl[g_p_pos] == 0 { return false }
    if g_p_pos > 0 && tok_suppresses_newline(g_tok_kind[g_p_pos - 1]) { return false }
    if k == TK_DOT || k == TK_ELSE || k == TK_CATCH || k == TK_WHERE || k == TK_WITH || k == TK_THROWS {
        return false
    }
    if k == TK_IDENT {
        let s: i64 = g_tok_sym[g_p_pos]
        if s == SYM_REQUIRES || s == SYM_ENSURES || s == SYM_ON_CLOSE { return false }
    }
    true
}

fn p_ident_sym() -> i64 {
    let k = g_tok_kind[g_p_pos]
    if k == TK_IDENT || k == TK_SELF_LOWER || k == TK_SELF_UPPER || (k >= TK_AS && k <= TK_WITH) {
        let s: i64 = g_tok_sym[g_p_pos]
        g_p_pos += 1
        return s
    }
    diag_error("expected_ident", "expected identifier", p_start(), p_end(), "")
    0
}

fn p_ident() -> str {
    sym_str(p_ident_sym())
}

fn p_member_ident_sym() -> i64 {
    let k = g_tok_kind[g_p_pos]
    if k == TK_INT {
        let s = sym_intern_str(str.from_i64(g_tok_int[g_p_pos]))
        g_p_pos += 1
        return s
    }
    p_ident_sym()
}

// Skip balanced `[ ... ]` or `( ... )` when we don't need full generic AST
fn p_skip_balanced(open_k: i64, close_k: i64) {
    if !p_at(open_k) { return }
    p_bump()
    var depth: i64 = 1
    while !p_eof() && depth > 0 {
        let k = p_kind()
        if k == open_k { depth += 1 }
        else if k == close_k { depth -= 1 }
        p_bump()
    }
}

// Parse `[T, U: Trait1 + Trait2]` into `g_gp_*`; returns packed `(start << 16) | count` or `0`.
fn parse_generic_params() -> i64 {
    if !p_at(TK_LBRACKET) { return 0 }
    p_bump()
    let st = g_gp_name.len()
    var cnt: i64 = 0
    while !p_at(TK_RBRACKET) && !p_eof() {
        let loop_pos = g_p_pos
        let is_const = p_eat(TK_CONST)
        let psym = p_ident_sym()
        let bst = g_gp_bounds.len()
        if p_eat(TK_COLON) {
            if is_const {
                let _ = parse_type()
            } else {
                let bt = parse_type()
                let bsym: i64 = g_n_sym0[bt]
                if bsym > 0 { g_gp_bounds.push(bsym) }
                while p_eat(TK_PLUS) {
                    let bt2 = parse_type()
                    let bsym2: i64 = g_n_sym0[bt2]
                    if bsym2 > 0 { g_gp_bounds.push(bsym2) }
                }
            }
        }
        if p_eat(TK_EQ) {
            let _ = parse_type()
        }
        g_gp_name.push(psym)
        g_gp_bstart.push(bst)
        g_gp_blen.push(g_gp_bounds.len() - bst)
        cnt += 1
        if !p_eat(TK_COMMA) { break }
        if g_p_pos == loop_pos { p_bump() }
    }
    p_expect(TK_RBRACKET, "`]`")
    if cnt <= 0 { return 0 }
    (st << 16) | (cnt & 0xFFFF)
}

fn gp_append_bound(gp_idx: i64, bsym: i64) {
    if bsym <= 0 { return }
    let old_st: i64 = g_gp_bstart[gp_idx]
    let old_len: i64 = g_gp_blen[gp_idx]
    let new_st = g_gp_bounds.len()
    var k: i64 = 0
    while k < old_len {
        g_gp_bounds.push(g_gp_bounds[old_st + k])
        k += 1
    }
    g_gp_bounds.push(bsym)
    g_gp_bstart[gp_idx] = new_st
    g_gp_blen[gp_idx] = old_len + 1
}

fn parse_where_clause(gp_packed: i64) {
    let gp_st = gp_packed >> 16
    let gp_cnt = gp_packed & 0xFFFF
    while !p_at(TK_LBRACE) && !p_at(TK_EQ) && !p_at(TK_SEMI) && !p_eof() {
        if p_at_sym(SYM_REQUIRES) || p_at_sym(SYM_ENSURES) { break }
        if gp_cnt > 0 && g_tok_kind[g_p_pos] == TK_IDENT && p_peek_kind(1) == TK_COLON {
            let tsym: i64 = g_tok_sym[g_p_pos]
            var found: i64 = -1
            var gi: i64 = 0
            while gi < gp_cnt {
                if g_gp_name[gp_st + gi] == tsym { found = gp_st + gi; break }
                gi += 1
            }
            g_p_pos += 2
            let bt = parse_type()
            if found >= 0 { gp_append_bound(found, g_n_sym0[bt]) }
            while p_eat(TK_PLUS) {
                let bt2 = parse_type()
                if found >= 0 { gp_append_bound(found, g_n_sym0[bt2]) }
            }
            let _ = p_eat(TK_COMMA)
            continue
        }
        p_bump()
    }
}

// Parse explicit type argument list `[T1, T2, ...]` into `g_targ_nodes`; returns packed `(start << 16) | count` or `0`.
fn parse_type_args_brackets() -> i64 {
    if !p_at(TK_LBRACKET) { return 0 }
    g_p_pos += 1
    var args = Vec.with_capacity(4)
    while !p_at(TK_RBRACKET) && !p_eof() {
        let loop_pos = g_p_pos
        args.push(parse_type())
        if !p_eat(TK_COMMA) { break }
        if g_p_pos == loop_pos { p_bump() }
    }
    p_expect(TK_RBRACKET, "`]`")
    let cnt = args.len()
    if cnt <= 0 { return 0 }
    let st = g_targ_nodes.len()
    var i: i64 = 0
    while i < cnt {
        g_targ_nodes.push(args[i])
        i += 1
    }
    (st << 16) | (cnt & 0xFFFF)
}

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------
fn parse_of_prov_clause() -> i64 {
    if !p_at_sym(SYM_OF) || p_peek_kind(1) != TK_LPAREN { return 0 }
    g_p_pos += 2
    var sb = StringBuilder.with_capacity(32)
    var depth: i64 = 1
    while !p_eof() && depth > 0 {
        if p_at(TK_LPAREN) { depth += 1; sb.push_byte(40); g_p_pos += 1 }
        else if p_at(TK_RPAREN) {
            depth -= 1
            if depth > 0 { sb.push_byte(41) }
            g_p_pos += 1
        } else if p_at(TK_COMMA) { sb.push_byte(44); g_p_pos += 1 }
        else if p_at(TK_DOT) { sb.push_byte(46); g_p_pos += 1 }
        else { sb.push_str(p_text()); p_bump() }
    }
    sym_intern_str(sb.finish())
}

fn parse_type() -> i64 {
    let st = p_start()
    var base = parse_base_type()
    // Optional `?` (Option)
    while p_eat(TK_QUESTION) {
        base = ast_new_sym(NK_TY_OPT, st, p_prev_end(), base, 0, 0, 0, 0, 0)
    }
    // Optional trailing provenance clause `of(static)` / `of(a, b)` on any type
    if p_at_sym(SYM_OF) && p_peek_kind(1) == TK_LPAREN {
        let ps = parse_of_prov_clause()
        if ps > 0 { ast_set_ty_prov(base, ps) }
    }
    // Optional union `A | B` (suppressed inside `|param: Ty|` closure param lists)
    while g_p_no_pipe_type == 0 && p_at(TK_PIPE) {
        p_bump()
        let _rhs = parse_base_type()
    }
    base
}

fn parse_base_type() -> i64 {
    let st = p_start()
    let k0 = g_tok_kind[g_p_pos]
    // Fast path: plain identifier type (`i64`, `str`, `bool`, `Vec`, `MirMod`, etc.)
    if k0 == TK_IDENT {
        let s0: i64 = g_tok_sym[g_p_pos]
        if s0 == SYM_REF {
            g_p_pos += 1
            var is_mut: i64 = 0
            if p_eat(TK_MUT) { is_mut = 1 }
            let inner = parse_base_type()
            var prov_sym: i64 = 0
            if p_at_sym(SYM_OF) {
                g_p_pos += 1
                if p_at(TK_LPAREN) {
                    g_p_pos += 1
                    var sb = StringBuilder.with_capacity(32)
                    var depth: i64 = 1
                    while !p_eof() && depth > 0 {
                        if p_at(TK_LPAREN) { depth += 1; sb.push_byte(40); g_p_pos += 1 }
                        else if p_at(TK_RPAREN) {
                            depth -= 1
                            if depth > 0 { sb.push_byte(41) }
                            g_p_pos += 1
                        } else if p_at(TK_COMMA) { sb.push_byte(44); g_p_pos += 1 }
                        else if p_at(TK_DOT) { sb.push_byte(46); g_p_pos += 1 }
                        else { sb.push_str(p_text()); p_bump() }
                    }
                    prov_sym = sym_intern_str(sb.finish())
                }
            }
            return ast_new_sym(NK_TY_REF, st, p_prev_end(), is_mut, inner, 0, 0, prov_sym, 0)
        }
        if s0 == SYM_OF && p_peek_kind(1) == TK_LPAREN {
            g_p_pos += 1
            p_skip_balanced(TK_LPAREN, TK_RPAREN)
            return ast_new_sym(NK_TY_PATH, st, p_prev_end(), 0, 0, 0, 0, SYM_OF, SYM_OF)
        }
        if s0 == SYM_OWN {
            g_p_pos += 1
            let _ = p_eat(TK_MUT)
            return parse_base_type()
        }
        g_p_pos += 1
        var full_sym = s0
        var last_sym = s0
        if g_tok_kind[g_p_pos] == TK_DOT {
            var full_sb = StringBuilder.with_capacity(32)
            full_sb.push_str(sym_str(s0))
            while p_eat(TK_DOT) {
                last_sym = p_ident_sym()
                full_sb.push_byte(46)
                full_sb.push_str(sym_str(last_sym))
            }
            full_sym = sym_intern_str(full_sb.finish())
        }
        if g_tok_kind[g_p_pos] == TK_LBRACKET && g_tok_nl[g_p_pos] == 0 {
            g_p_pos += 1
            let mark = g_kid_stk.len()
            while !p_at(TK_RBRACKET) && !p_eof() {
                g_kid_stk.push(parse_type())
                if !p_eat(TK_COMMA) { break }
            }
            p_expect(TK_RBRACKET, "`]`")
            let id = ast_new_sym(NK_TY_PATH, st, p_prev_end(), 0, 0, 0, 0, full_sym, last_sym)
            ast_commit_kids(id, mark)
            return id
        }
        return ast_new_sym(NK_TY_PATH, st, p_prev_end(), 0, 0, 0, 0, full_sym, last_sym)
    }
    // `&[mut] T`
    if k0 == TK_AMP {
        g_p_pos += 1
        var is_mut: i64 = 0
        if p_eat(TK_MUT) { is_mut = 1 }
        let inner = parse_base_type()
        var prov_sym: i64 = 0
        if p_at_sym(SYM_OF) {
            g_p_pos += 1
            if p_at(TK_LPAREN) {
                g_p_pos += 1
                var sb = StringBuilder.with_capacity(32)
                var depth: i64 = 1
                while !p_eof() && depth > 0 {
                    if p_at(TK_LPAREN) { depth += 1; sb.push_byte(40); g_p_pos += 1 }
                    else if p_at(TK_RPAREN) {
                        depth -= 1
                        if depth > 0 { sb.push_byte(41) }
                        g_p_pos += 1
                    } else if p_at(TK_COMMA) { sb.push_byte(44); g_p_pos += 1 }
                    else if p_at(TK_DOT) { sb.push_byte(46); g_p_pos += 1 }
                    else { sb.push_str(p_text()); p_bump() }
                }
                prov_sym = sym_intern_str(sb.finish())
            }
        }
        return ast_new_sym(NK_TY_REF, st, p_prev_end(), is_mut, inner, 0, 0, prov_sym, 0)
    }
    // `mut T`
    if k0 == TK_MUT {
        g_p_pos += 1
        let inner = parse_base_type()
        return ast_new_sym(NK_TY_REF, st, p_prev_end(), 1, inner, 0, 0, 0, 0)
    }
    // `dyn Trait`
    if k0 == TK_DYN {
        g_p_pos += 1
        let inner = parse_base_type()
        g_n_start[inner] = st
        ast_mark_dyn_ty(inner)
        return inner
    }
    // `never`, `Never`, or `!`
    if k0 == TK_NEVER || k0 == TK_BANG || (k0 == TK_IDENT && g_tok_sym[g_p_pos] == SYM_NEVER_UPPER) {
        g_p_pos += 1
        return ast_new_sym(NK_TY_NEVER, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
    }
    // Refined type `{ x: T | pred }`
    if k0 == TK_LBRACE {
        g_p_pos += 1
        let bsym = p_ident_sym()
        p_expect(TK_COLON, "`:`")
        let saved_np = g_p_no_pipe_type
        g_p_no_pipe_type = 1
        let bty = parse_type()
        g_p_no_pipe_type = saved_np
        var pred: i64 = -1
        if p_eat(TK_PIPE) {
            pred = parse_expr()
        }
        p_expect(TK_RBRACE, "`}`")
        return ast_new_sym(NK_TY_REFINED, st, p_prev_end(), bty, pred, 0, 0, bsym, 0)
    }
    // Slice `[T]` or fixed array `[T; N]`
    if k0 == TK_LBRACKET {
        g_p_pos += 1
        let elem = parse_type()
        if p_eat(TK_SEMI) {
            let len_e = parse_expr()
            p_expect(TK_RBRACKET, "`]`")
            return ast_new_sym(NK_TY_ARRAY, st, p_prev_end(), elem, len_e, 0, 0, 0, 0)
        }
        p_expect(TK_RBRACKET, "`]`")
        return ast_new_sym(NK_TY_SLICE, st, p_prev_end(), elem, 0, 0, 0, 0, 0)
    }
    // Tuple / unit `(T1, T2)` or `()`
    if k0 == TK_LPAREN {
        g_p_pos += 1
        if p_eat(TK_RPAREN) {
            return ast_new_sym(NK_TY_UNIT, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
        }
        let mark = g_kid_stk.len()
        while !p_at(TK_RPAREN) && !p_eof() {
            g_kid_stk.push(parse_type())
            if !p_eat(TK_COMMA) { break }
        }
        p_expect(TK_RPAREN, "`)`")
        let id = ast_new_sym(NK_TY_TUPLE, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
        ast_commit_kids(id, mark)
        return id
    }
    // Function type `fn(T1, T2) -> R`
    if k0 == TK_FN {
        g_p_pos += 1
        p_expect(TK_LPAREN, "`(`")
        let mark = g_kid_stk.len()
        while !p_at(TK_RPAREN) && !p_eof() {
            g_kid_stk.push(parse_type())
            if !p_eat(TK_COMMA) { break }
        }
        p_expect(TK_RPAREN, "`)`")
        var rty: i64 = -1
        if p_eat(TK_ARROW) { rty = parse_type() }
        if p_eat(TK_THROWS) { let _ = parse_type() }
        if p_eat(TK_WITH) { let _ = parse_effect_row_skip() }
        let id = ast_new_sym(NK_TY_FN, st, p_prev_end(), rty, 0, 0, 0, 0, 0)
        ast_commit_kids(id, mark)
        return id
    }
    // Keyword-as-type-name (`Self`, etc.)
    let first_sym = p_ident_sym()
    var full_sym = first_sym
    var last_sym = first_sym
    if g_tok_kind[g_p_pos] == TK_DOT {
        var full_sb = StringBuilder.with_capacity(32)
        full_sb.push_str(sym_str(first_sym))
        while p_eat(TK_DOT) {
            last_sym = p_ident_sym()
            full_sb.push_byte(46)
            full_sb.push_str(sym_str(last_sym))
        }
        full_sym = sym_intern_str(full_sb.finish())
    }
    if g_tok_kind[g_p_pos] == TK_LBRACKET && g_tok_nl[g_p_pos] == 0 {
        g_p_pos += 1
        let mark = g_kid_stk.len()
        while !p_at(TK_RBRACKET) && !p_eof() {
            g_kid_stk.push(parse_type())
            if !p_eat(TK_COMMA) { break }
        }
        p_expect(TK_RBRACKET, "`]`")
        let id = ast_new_sym(NK_TY_PATH, st, p_prev_end(), 0, 0, 0, 0, full_sym, last_sym)
        ast_commit_kids(id, mark)
        return id
    }
    ast_new_sym(NK_TY_PATH, st, p_prev_end(), 0, 0, 0, 0, full_sym, last_sym)
}

fn parse_effect_row_skip() -> i64 {
    if p_eat(TK_LPAREN) {
        while !p_at(TK_RPAREN) && !p_eof() {
            let _ = parse_type()
            if !p_eat(TK_COMMA) && !p_eat(TK_PLUS) { break }
        }
        p_expect(TK_RPAREN, "`)`")
        return 0
    }
    let _ = parse_type()
    while p_eat(TK_PLUS) {
        let _ = parse_type()
    }
    0
}

// ---------------------------------------------------------------------------
// Patterns
// ---------------------------------------------------------------------------
fn parse_pattern() -> i64 {
    let st = p_start()
    var first = parse_base_pattern()
    if p_at(TK_PIPE) {
        let mark = g_kid_stk.len()
        g_kid_stk.push(first)
        while p_eat(TK_PIPE) {
            g_kid_stk.push(parse_base_pattern())
        }
        let id = ast_new_sym(NK_PAT_OR, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
        ast_commit_kids(id, mark)
        return id
    }
    first
}

fn parse_base_pattern() -> i64 {
    let st = p_start()
    let k0 = g_tok_kind[g_p_pos]
    // Fast path: plain identifier or `_` (98% of `let x = ...` / `var i = ...`)
    if k0 == TK_IDENT {
        let s0: i64 = g_tok_sym[g_p_pos]
        if s0 == SYM_UNDERSCORE {
            g_p_pos += 1
            return ast_new_sym(NK_PAT_WILD, st, p_prev_end(), 0, 0, 0, 0, SYM_UNDERSCORE, 0)
        }
        if !(s0 == SYM_REF && p_peek_kind(1) == TK_IDENT) {
            g_p_pos += 1
            let nk = g_tok_kind[g_p_pos]
            if nk != TK_DOT && !(nk == TK_LBRACKET && g_tok_nl[g_p_pos] == 0) &&
                !(nk == TK_LPAREN && g_tok_nl[g_p_pos] == 0) && !(nk == TK_LBRACE && g_tok_nl[g_p_pos] == 0)
            {
                return ast_new_sym(NK_PAT_IDENT, st, p_prev_end(), 0, 0, 0, 0, s0, 0)
            }
            // Fall through to qualified/variant pattern starting with `s0`
            return parse_ident_pattern_tail(st, 0, s0)
        }
    }
    // Negative number literal or range pattern
    if k0 == TK_MINUS && (p_peek_kind(1) == TK_INT || p_peek_kind(1) == TK_FLOAT) {
        g_p_pos += 1
        let v = 0 - p_int()
        g_p_pos += 1
        let lit = ast_new_sym(NK_LIT_INT, st, p_prev_end(), v, 0, 0, 0, 0, 0)
        if p_at(TK_DOTDOT) || p_at(TK_DOTDOTEQ) {
            var incl: i64 = 0
            if p_at(TK_DOTDOTEQ) { incl = 1 }
            g_p_pos += 1
            let hi = parse_pat_lit_expr()
            return ast_new_sym(NK_PAT_RANGE, st, p_prev_end(), lit, hi, incl, 0, 0, 0)
        }
        return ast_new_sym(NK_PAT_LIT, st, p_prev_end(), lit, 0, 0, 0, 0, 0)
    }
    if k0 == TK_INT || k0 == TK_CHAR || k0 == TK_BYTE || k0 == TK_STR || k0 == TK_TRUE || k0 == TK_FALSE {
        let lit = parse_pat_lit_expr()
        if p_at(TK_DOTDOT) || p_at(TK_DOTDOTEQ) {
            var incl: i64 = 0
            if p_at(TK_DOTDOTEQ) { incl = 1 }
            g_p_pos += 1
            let hi = parse_pat_lit_expr()
            return ast_new_sym(NK_PAT_RANGE, st, p_prev_end(), lit, hi, incl, 0, 0, 0)
        }
        return ast_new_sym(NK_PAT_LIT, st, p_prev_end(), lit, 0, 0, 0, 0, 0)
    }
    // Tuple pattern `(a, b)`
    if k0 == TK_LPAREN {
        g_p_pos += 1
        let mark = g_kid_stk.len()
        while !p_at(TK_RPAREN) && !p_eof() {
            g_kid_stk.push(parse_pattern())
            if !p_eat(TK_COMMA) { break }
        }
        p_expect(TK_RPAREN, "`)`")
        let id = ast_new_sym(NK_PAT_TUPLE, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
        ast_commit_kids(id, mark)
        return id
    }
    // Shorthand enum variant `.Variant(...)`
    if k0 == TK_DOT {
        g_p_pos += 1
        let vsym = p_ident_sym()
        let mark = g_kid_stk.len()
        if p_eat(TK_LPAREN) {
            while !p_at(TK_RPAREN) && !p_eof() {
                g_kid_stk.push(parse_pattern())
                if !p_eat(TK_COMMA) { break }
            }
            p_expect(TK_RPAREN, "`)`")
        } else if p_eat(TK_LBRACE) {
            while !p_at(TK_RBRACE) && !p_eof() {
                if p_eat(TK_DOTDOT) { break }
                let fsym = p_ident_sym()
                if p_eat(TK_COLON) { g_kid_stk.push(parse_pattern()) }
                else { g_kid_stk.push(ast_new_sym(NK_PAT_IDENT, st, p_prev_end(), 0, 0, 0, 0, fsym, 0)) }
                if !p_eat(TK_COMMA) { break }
            }
            p_expect(TK_RBRACE, "`}`")
        }
        let id = ast_new_sym(NK_PAT_VARIANT, st, p_prev_end(), 0, 0, 0, 0, vsym, vsym)
        ast_commit_kids(id, mark)
        return id
    }
    // `mut x` or `ref x` or `&x`
    var is_mut: i64 = 0
    if p_eat(TK_MUT) { is_mut = 1 }
    if p_eat(TK_AMP) {
        if p_eat(TK_MUT) { is_mut = 1 }
    }
    if p_at_sym(SYM_REF) && p_peek_kind(1) == TK_IDENT {
        g_p_pos += 1
        if p_eat(TK_MUT) { is_mut = 1 }
    }
    let first_sym = p_ident_sym()
    parse_ident_pattern_tail(st, is_mut, first_sym)
}

fn parse_ident_pattern_tail(st: i64, is_mut: i64, first_sym: i64) -> i64 {
    var full_sym = first_sym
    var last_sym = first_sym
    var has_dot = false
    var pat_targs: i64 = 0
    if g_tok_kind[g_p_pos] == TK_LBRACKET && g_tok_nl[g_p_pos] == 0 && is_type_arg_brackets(first_sym) {
        pat_targs = parse_type_args_brackets()
    }
    if g_tok_kind[g_p_pos] == TK_DOT {
        has_dot = true
        var full_sb = StringBuilder.with_capacity(32)
        full_sb.push_str(sym_str(first_sym))
        while p_eat(TK_DOT) {
            last_sym = p_ident_sym()
            full_sb.push_byte(46)
            full_sb.push_str(sym_str(last_sym))
            if g_tok_kind[g_p_pos] == TK_LBRACKET && g_tok_nl[g_p_pos] == 0 && is_type_arg_brackets(last_sym) {
                pat_targs = parse_type_args_brackets()
            }
        }
        full_sym = sym_intern_str(full_sb.finish())
    }
    if g_tok_kind[g_p_pos] == TK_LPAREN && g_tok_nl[g_p_pos] == 0 {
        g_p_pos += 1
        let mark = g_kid_stk.len()
        while !p_at(TK_RPAREN) && !p_eof() {
            g_kid_stk.push(parse_pattern())
            if !p_eat(TK_COMMA) { break }
        }
        p_expect(TK_RPAREN, "`)`")
        let id = ast_new_sym(NK_PAT_VARIANT, st, p_prev_end(), 0, 0, 0, 0, last_sym, full_sym)
        ast_commit_kids(id, mark)
        if pat_targs != 0 { ast_set_targs(id, pat_targs >> 16, pat_targs & 0xFFFF) }
        return id
    }
    if g_tok_kind[g_p_pos] == TK_LBRACE && g_tok_nl[g_p_pos] == 0 {
        g_p_pos += 1
        let mark = g_kid_stk.len()
        while !p_at(TK_RBRACE) && !p_eof() {
            if p_eat(TK_DOTDOT) { let _ = p_eat(TK_COMMA); break }
            let fsym = p_ident_sym()
            if p_eat(TK_COLON) { g_kid_stk.push(parse_pattern()) }
            else { g_kid_stk.push(ast_new_sym(NK_PAT_IDENT, st, p_prev_end(), 0, 0, 0, 0, fsym, 0)) }
            if !p_eat(TK_COMMA) { break }
        }
        p_expect(TK_RBRACE, "`}`")
        let id = ast_new_sym(NK_PAT_VARIANT, st, p_prev_end(), 0, 0, 0, 0, last_sym, full_sym)
        ast_commit_kids(id, mark)
        if pat_targs != 0 { ast_set_targs(id, pat_targs >> 16, pat_targs & 0xFFFF) }
        return id
    }
    if has_dot {
        let id = ast_new_sym(NK_PAT_VARIANT, st, p_prev_end(), 0, 0, 0, 0, last_sym, full_sym)
        if pat_targs != 0 { ast_set_targs(id, pat_targs >> 16, pat_targs & 0xFFFF) }
        return id
    }
    ast_new_sym(NK_PAT_IDENT, st, p_prev_end(), is_mut, 0, 0, 0, first_sym, 0)
}

fn parse_pat_lit_expr() -> i64 {
    let st = p_start()
    if p_eat(TK_MINUS) {
        let v = 0 - p_int()
        g_p_pos += 1
        return ast_new_sym(NK_LIT_INT, st, p_prev_end(), v, 0, 0, 0, 0, 0)
    }
    let k = g_tok_kind[g_p_pos]
    if k == TK_INT {
        let v = g_tok_int[g_p_pos]
        let sf = g_tok_tag_sym[g_p_pos]
        g_p_pos += 1
        return ast_new_sym(NK_LIT_INT, st, p_prev_end(), v, 0, 0, 0, 0, sf)
    }
    if k == TK_CHAR {
        let v = g_tok_int[g_p_pos]
        g_p_pos += 1
        return ast_new_sym(NK_LIT_CHAR, st, p_prev_end(), v, 0, 0, 0, 0, 0)
    }
    if k == TK_BYTE {
        let v = g_tok_int[g_p_pos]
        g_p_pos += 1
        return ast_new_sym(NK_LIT_BYTE, st, p_prev_end(), v, 0, 0, 0, 0, 0)
    }
    if k == TK_STR {
        let s = p_text()
        g_p_pos += 1
        return ast_new_sym(NK_LIT_STR, st, p_prev_end(), 0, 0, 0, 0, ast_lit_put(s), 0)
    }
    if k == TK_TRUE {
        g_p_pos += 1
        return ast_new_sym(NK_LIT_BOOL, st, p_prev_end(), 1, 0, 0, 0, SYM_TRUE, 0)
    }
    if k == TK_FALSE {
        g_p_pos += 1
        return ast_new_sym(NK_LIT_BOOL, st, p_prev_end(), 0, 0, 0, 0, SYM_FALSE, 0)
    }
    p_bump()
    ast_new_sym(NK_LIT_INT, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
}

// ---------------------------------------------------------------------------
// Blocks & Statements
// ---------------------------------------------------------------------------
fn parse_block() -> i64 {
    let st = p_start()
    p_expect(TK_LBRACE, "`{`")
    let mark = g_kid_stk.len()
    var tail: i64 = -1

    while !p_at(TK_RBRACE) && !p_eof() {
        let loop_pos = g_p_pos
        if p_eat(TK_SEMI) { continue }
        let k = g_tok_kind[g_p_pos]
        if k == TK_LET || k == TK_VAR || k == TK_DEFER || k == TK_ERRDEFER || k == TK_CHECK || k == TK_USE {
            g_kid_stk.push(parse_stmt())
            let _ = p_eat(TK_SEMI)
        } else if k == TK_IDENT && g_tok_sym[g_p_pos] == SYM_ASSERT {
            g_kid_stk.push(parse_stmt())
            let _ = p_eat(TK_SEMI)
        } else if k == TK_FN || k == TK_STRUCT || k == TK_ENUM || k == TK_CONST || k == TK_TYPE {
            // Nested item inside block
            let _ = parse_item()
        } else {
            let e = parse_expr()
            if p_eat(TK_SEMI) {
                g_kid_stk.push(ast_new_sym(NK_STMT_EXPR, g_n_start[e], p_prev_end(), e, 0, 0, 0, 0, 0))
            } else if p_at(TK_RBRACE) {
                tail = e
                break
            } else {
                g_kid_stk.push(ast_new_sym(NK_STMT_EXPR, g_n_start[e], g_n_end[e], e, 0, 0, 0, 0, 0))
            }
        }
        if g_p_pos == loop_pos { p_bump() }
    }
    let en = p_expect(TK_RBRACE, "`}`")
    let id = ast_new_sym(NK_BLOCK, st, en, tail, 0, 0, 0, 0, 0)
    ast_commit_kids(id, mark)
    id
}

fn parse_stmt() -> i64 {
    let st = p_start()
    let k = g_tok_kind[g_p_pos]
    if k == TK_LET || k == TK_VAR || k == TK_USE {
        var is_var = k == TK_VAR
        g_p_pos += 1
        if k == TK_USE && p_eat(TK_MUT) { is_var = true }
        var is_ref: i64 = 0
        if p_eat(TK_AMP) { is_ref = 1 }
        else if p_at_sym(SYM_REF) && p_peek_kind(1) == TK_IDENT {
            g_p_pos += 1
            is_ref = 1
        }
        let pat = parse_pattern()
        var bsym: i64 = 0
        if g_n_kind[pat] == NK_PAT_IDENT { bsym = g_n_sym0[pat] }
        var ty: i64 = -1
        if p_eat(TK_COLON) { ty = parse_type() }
        var init_e: i64 = -1
        if p_eat(TK_EQ) { init_e = parse_expr() }
        var sk = NK_STMT_LET
        if is_var { sk = NK_STMT_VAR }
        return ast_new_sym(sk, st, p_prev_end(), ty, init_e, is_ref, pat, bsym, 0)
    }
    if k == TK_DEFER || k == TK_ERRDEFER {
        var is_err: i64 = 0
        if k == TK_ERRDEFER { is_err = 1 }
        g_p_pos += 1
        let e = parse_expr()
        return ast_new_sym(NK_STMT_DEFER, st, p_prev_end(), e, is_err, 0, 0, 0, 0)
    }
    if k == TK_CHECK {
        g_p_pos += 1
        let saved = g_p_no_struct
        g_p_no_struct = 1
        let cond = parse_expr()
        g_p_no_struct = saved
        p_expect(TK_ELSE, "`else`")
        let else_e = parse_expr()
        return ast_new_sym(NK_STMT_CHECK, st, p_prev_end(), cond, else_e, 0, 0, 0, 0)
    }
    if k == TK_IDENT && g_tok_sym[g_p_pos] == SYM_ASSERT {
        g_p_pos += 1
        var cond: i64 = -1
        var msg: i64 = -1
        if p_eat(TK_LPAREN) {
            cond = parse_expr()
            if p_eat(TK_COMMA) {
                if !p_at(TK_RPAREN) { msg = parse_expr() }
            }
            p_expect(TK_RPAREN, "`)`")
        } else {
            cond = parse_expr()
            if p_eat(TK_COMMA) { msg = parse_expr() }
        }
        return ast_new_sym(NK_STMT_ASSERT, st, p_prev_end(), cond, msg, 0, 0, 0, 0)
    }
    let e = parse_expr()
    ast_new_sym(NK_STMT_EXPR, st, p_prev_end(), e, 0, 0, 0, 0, 0)
}

// ---------------------------------------------------------------------------
// Expressions (Precedence Climbing)
// ---------------------------------------------------------------------------
fn parse_expr() -> i64 {
    parse_assign()
}

fn parse_assign() -> i64 {
    let st = p_start()
    let lhs = parse_coalesce()
    let k = g_tok_kind[g_p_pos]
    var aop: i64 = 0
    if k == TK_EQ { aop = AOP_ASSIGN }
    else if k >= TK_PLUSEQ && k <= TK_SHREQ {
        if k == TK_PLUSEQ { aop = AOP_ADD }
        else if k == TK_MINUSEQ { aop = AOP_SUB }
        else if k == TK_STAREQ { aop = AOP_MUL }
        else if k == TK_SLASHEQ { aop = AOP_DIV }
        else if k == TK_PERCENTEQ { aop = AOP_MOD }
        else if k == TK_AMPEQ { aop = AOP_BITAND }
        else if k == TK_PIPEEQ { aop = AOP_BITOR }
        else if k == TK_CARETEQ { aop = AOP_BITXOR }
        else if k == TK_SHLEQ { aop = AOP_SHL }
        else if k == TK_SHREQ { aop = AOP_SHR }
    }
    if aop != 0 {
        g_p_pos += 1
        let rhs = parse_assign()
        return ast_new_sym(NK_ASSIGN, st, p_prev_end(), aop, lhs, rhs, 0, 0, 0)
    }
    lhs
}

fn parse_coalesce() -> i64 {
    let st = p_start()
    var lhs = parse_or()
    while p_eat(TK_QUESTQUEST) {
        let rhs = parse_or()
        lhs = ast_new_sym(NK_BINARY, st, p_prev_end(), BOP_COALESCE, lhs, rhs, 0, 0, 0)
    }
    lhs
}

fn parse_or() -> i64 {
    let st = p_start()
    var lhs = parse_and()
    while p_eat(TK_PIPEPIPE) {
        let rhs = parse_and()
        lhs = ast_new_sym(NK_BINARY, st, p_prev_end(), BOP_OR, lhs, rhs, 0, 0, 0)
    }
    lhs
}

fn parse_and() -> i64 {
    let st = p_start()
    var lhs = parse_is()
    while p_eat(TK_AMPAMP) {
        let rhs = parse_is()
        lhs = ast_new_sym(NK_BINARY, st, p_prev_end(), BOP_AND, lhs, rhs, 0, 0, 0)
    }
    lhs
}

fn parse_is() -> i64 {
    let st = p_start()
    var lhs = parse_eq()
    if p_eat(TK_IS) {
        let pat = parse_pattern()
        lhs = ast_new_sym(NK_IS, st, p_prev_end(), lhs, pat, 0, 0, 0, 0)
    }
    lhs
}

fn parse_eq() -> i64 {
    let st = p_start()
    var lhs = parse_rel()
    while g_tok_kind[g_p_pos] == TK_EQEQ || g_tok_kind[g_p_pos] == TK_BANGEQ {
        let op = if g_tok_kind[g_p_pos] == TK_BANGEQ { BOP_NE } else { BOP_EQ }
        g_p_pos += 1
        let rhs = parse_rel()
        lhs = ast_new_sym(NK_BINARY, st, p_prev_end(), op, lhs, rhs, 0, 0, 0)
    }
    lhs
}

fn parse_rel() -> i64 {
    let st = p_start()
    var lhs = parse_range()
    while true {
        let k = g_tok_kind[g_p_pos]
        var op: i64 = 0
        if k == TK_LT { op = BOP_LT }
        else if k == TK_LTEQ { op = BOP_LE }
        else if k == TK_GT { op = BOP_GT }
        else if k == TK_GTEQ { op = BOP_GE }
        else { break }
        g_p_pos += 1
        let rhs = parse_range()
        lhs = ast_new_sym(NK_BINARY, st, p_prev_end(), op, lhs, rhs, 0, 0, 0)
    }
    lhs
}

fn parse_range() -> i64 {
    let st = p_start()
    let k0 = g_tok_kind[g_p_pos]
    if k0 == TK_DOTDOT || k0 == TK_DOTDOTEQ {
        let incl = if k0 == TK_DOTDOTEQ { 1 } else { 0 }
        g_p_pos += 1
        var rhs: i64 = -1
        if can_start_expr() { rhs = parse_bitor() }
        return ast_new_sym(NK_RANGE, st, p_prev_end(), -1, rhs, incl, 0, 0, 0)
    }
    var lhs = parse_bitor()
    let k1 = g_tok_kind[g_p_pos]
    if k1 == TK_DOTDOT || k1 == TK_DOTDOTEQ {
        let incl = if k1 == TK_DOTDOTEQ { 1 } else { 0 }
        g_p_pos += 1
        var rhs: i64 = -1
        if can_start_expr() { rhs = parse_bitor() }
        return ast_new_sym(NK_RANGE, st, p_prev_end(), lhs, rhs, incl, 0, 0, 0)
    }
    lhs
}

fn parse_bitor() -> i64 {
    let st = p_start()
    var lhs = parse_bitxor()
    while p_eat(TK_PIPE) {
        let rhs = parse_bitxor()
        lhs = ast_new_sym(NK_BINARY, st, p_prev_end(), BOP_BITOR, lhs, rhs, 0, 0, 0)
    }
    lhs
}

fn parse_bitxor() -> i64 {
    let st = p_start()
    var lhs = parse_bitand()
    while p_eat(TK_CARET) {
        let rhs = parse_bitand()
        lhs = ast_new_sym(NK_BINARY, st, p_prev_end(), BOP_BITXOR, lhs, rhs, 0, 0, 0)
    }
    lhs
}

fn parse_bitand() -> i64 {
    let st = p_start()
    var lhs = parse_shift()
    while p_eat(TK_AMP) {
        let rhs = parse_shift()
        lhs = ast_new_sym(NK_BINARY, st, p_prev_end(), BOP_BITAND, lhs, rhs, 0, 0, 0)
    }
    lhs
}

fn parse_shift() -> i64 {
    let st = p_start()
    var lhs = parse_add()
    while g_tok_kind[g_p_pos] == TK_SHL || g_tok_kind[g_p_pos] == TK_SHR {
        let op = if g_tok_kind[g_p_pos] == TK_SHR { BOP_SHR } else { BOP_SHL }
        g_p_pos += 1
        let rhs = parse_add()
        lhs = ast_new_sym(NK_BINARY, st, p_prev_end(), op, lhs, rhs, 0, 0, 0)
    }
    lhs
}

fn parse_add() -> i64 {
    let st = p_start()
    var lhs = parse_mul()
    while (g_tok_kind[g_p_pos] == TK_PLUS || g_tok_kind[g_p_pos] == TK_MINUS) && g_tok_nl[g_p_pos] == 0 {
        let op = if g_tok_kind[g_p_pos] == TK_MINUS { BOP_SUB } else { BOP_ADD }
        g_p_pos += 1
        let rhs = parse_mul()
        lhs = ast_new_sym(NK_BINARY, st, p_prev_end(), op, lhs, rhs, 0, 0, 0)
    }
    lhs
}

fn parse_mul() -> i64 {
    let st = p_start()
    var lhs = parse_cast()
    while g_tok_nl[g_p_pos] == 0 {
        let k = g_tok_kind[g_p_pos]
        var op: i64 = 0
        if k == TK_STAR { op = BOP_MUL }
        else if k == TK_SLASH { op = BOP_DIV }
        else if k == TK_PERCENT { op = BOP_MOD }
        else { break }
        g_p_pos += 1
        let rhs = parse_cast()
        lhs = ast_new_sym(NK_BINARY, st, p_prev_end(), op, lhs, rhs, 0, 0, 0)
    }
    lhs
}

fn parse_cast() -> i64 {
    let st = p_start()
    var lhs = parse_unary()
    while p_eat(TK_AS) {
        let ty = parse_type()
        lhs = ast_new_sym(NK_CAST, st, p_prev_end(), lhs, ty, 0, 0, 0, 0)
    }
    lhs
}

fn parse_unary() -> i64 {
    let st = p_start()
    let k = g_tok_kind[g_p_pos]
    if k == TK_MINUS {
        g_p_pos += 1
        let e = parse_unary()
        return ast_new_sym(NK_UNARY, st, p_prev_end(), UOP_NEG, e, 0, 0, 0, 0)
    }
    if k == TK_BANG {
        g_p_pos += 1
        let e = parse_unary()
        return ast_new_sym(NK_UNARY, st, p_prev_end(), UOP_NOT, e, 0, 0, 0, 0)
    }
    if k == TK_TILDE {
        g_p_pos += 1
        let e = parse_unary()
        return ast_new_sym(NK_UNARY, st, p_prev_end(), UOP_BITNOT, e, 0, 0, 0, 0)
    }
    if k == TK_TAKE {
        g_p_pos += 1
        let e = parse_unary()
        return ast_new_sym(NK_UNARY, st, p_prev_end(), UOP_TAKE, e, 0, 0, 0, 0)
    }
    if k == TK_MUT {
        g_p_pos += 1
        let e = parse_unary()
        return ast_new_sym(NK_UNARY, st, p_prev_end(), UOP_MUT, e, 0, 0, 0, 0)
    }
    if k == TK_AMP {
        g_p_pos += 1
        if p_eat(TK_MUT) {
            let e = parse_unary()
            return ast_new_sym(NK_UNARY, st, p_prev_end(), UOP_MUT, e, 0, 0, 0, 0)
        }
        return parse_unary()
    }
    parse_postfix()
}

fn parse_call_args_into() {
    p_expect(TK_LPAREN, "`(`")
    let saved = g_p_no_struct
    g_p_no_struct = 0
    while !p_at(TK_RPAREN) && !p_eof() {
        let ast_st = p_start()
        var mode = PM_READ
        var label_sym: i64 = 0
        if g_tok_kind[g_p_pos] == TK_IDENT && p_peek_kind(1) == TK_COLON {
            label_sym = g_tok_sym[g_p_pos]
            g_p_pos += 2
        }
        if p_eat(TK_MUT) { mode = PM_MUT }
        else if p_eat(TK_TAKE) { mode = PM_TAKE }
        let val = parse_expr()
        g_kid_stk.push(ast_new_sym(NK_ARG, ast_st, p_prev_end(), val, mode, 0, 0, label_sym, 0))
        if !p_eat(TK_COMMA) { break }
    }
    g_p_no_struct = saved
    p_expect(TK_RPAREN, "`)`")
}

fn parse_postfix() -> i64 {
    let st = p_start()
    var expr = parse_primary()
    loop {
        let k = g_tok_kind[g_p_pos]
        if k == TK_LPAREN && g_tok_nl[g_p_pos] == 0 {
            let mark = g_kid_stk.len()
            parse_call_args_into()
            if g_p_no_struct == 0 && g_tok_kind[g_p_pos] == TK_LBRACE && g_tok_nl[g_p_pos] == 0 {
                let cl = parse_trailing_closure_block()
                g_kid_stk.push(ast_new_sym(NK_ARG, g_n_start[cl], g_n_end[cl], cl, 0, 0, 0, 0, 0))
            }
            let id = ast_new_sym(NK_CALL, st, p_prev_end(), expr, 0, 0, 0, 0, 0)
            ast_commit_kids(id, mark)
            expr = id
            continue
        }
        if k == TK_DOT {
            // Do not steal a newline-prefixed `.Variant` match arm onto previous expression!
            if g_tok_nl[g_p_pos] != 0 {
                let ns = p_peek_sym(1)
                let c0 = sym_first(ns)
                if c0 >= 65 && c0 <= 90 { break }
            }
            g_p_pos += 1
            // Dynamic field access `val.(field)` or `val.(field.name)`
            if g_tok_kind[g_p_pos] == TK_LPAREN {
                g_p_pos += 1
                let saved = g_p_no_struct
                g_p_no_struct = 0
                let fe = parse_expr()
                g_p_no_struct = saved
                p_expect(TK_RPAREN, "`)`")
                expr = ast_new_sym(NK_FIELD_ACCESS, st, p_prev_end(), expr, fe, 0, 0, SYM_DYN_FIELD, 0)
                continue
            }
            let mem_sym = p_member_ident_sym()
            // Optional generic args on method/struct/enum `x.foo[T](...)` / `mod.Box[T] { ... }` / `mod.Maybe[T].Some(...)`
            var m_targs: i64 = 0
            if g_tok_kind[g_p_pos] == TK_LBRACKET && g_tok_nl[g_p_pos] == 0 && is_type_arg_brackets(mem_sym) {
                m_targs = parse_type_args_brackets()
            }
            let ak = g_tok_kind[g_p_pos]
            if ak == TK_LPAREN && g_tok_nl[g_p_pos] == 0 {
                let mark = g_kid_stk.len()
                parse_call_args_into()
                if g_p_no_struct == 0 && g_tok_kind[g_p_pos] == TK_LBRACE && g_tok_nl[g_p_pos] == 0 {
                    let cl = parse_trailing_closure_block()
                    g_kid_stk.push(ast_new_sym(NK_ARG, g_n_start[cl], g_n_end[cl], cl, 0, 0, 0, 0, 0))
                }
                let id = ast_new_sym(NK_METHOD_CALL, st, p_prev_end(), expr, 0, 0, 0, mem_sym, 0)
                ast_commit_kids(id, mark)
                if m_targs != 0 { ast_set_targs(id, m_targs >> 16, m_targs & 0xFFFF) }
                expr = id
            } else if g_p_no_struct == 0 && ak == TK_LBRACE && g_tok_nl[g_p_pos] == 0 && is_trailing_closure_ahead() {
                let cl = parse_trailing_closure_block()
                let mark = g_kid_stk.len()
                g_kid_stk.push(ast_new_sym(NK_ARG, g_n_start[cl], g_n_end[cl], cl, 0, 0, 0, 0, 0))
                let id = ast_new_sym(NK_METHOD_CALL, st, p_prev_end(), expr, 0, 0, 0, mem_sym, 0)
                ast_commit_kids(id, mark)
                if m_targs != 0 { ast_set_targs(id, m_targs >> 16, m_targs & 0xFFFF) }
                expr = id
            } else if g_p_no_struct == 0 && ak == TK_LBRACE && g_tok_nl[g_p_pos] == 0 && is_struct_lit_ahead() && g_n_kind[expr] == NK_PATH {
                let mod_alias_sym: i64 = g_n_sym0[expr]
                g_p_pos += 1
                let mark = g_kid_stk.len()
                while !p_at(TK_RBRACE) && !p_eof() {
                    if p_eat(TK_DOTDOT) {
                        let _rest = parse_expr()
                        let _ = p_eat(TK_COMMA)
                        break
                    }
                    let fst = p_start()
                    let fsym = p_ident_sym()
                    var fval: i64 = -1
                    if p_eat(TK_COLON) { fval = parse_expr() }
                    else { fval = ast_new_sym(NK_PATH, fst, p_prev_end(), 0, 0, 0, 0, fsym, fsym) }
                    g_kid_stk.push(ast_new_sym(NK_ARG, fst, p_prev_end(), fval, 0, 0, 0, fsym, 0))
                    if !p_eat(TK_COMMA) { break }
                }
                p_expect(TK_RBRACE, "`}`")
                let id = ast_new_sym(NK_STRUCT_LIT, st, p_prev_end(), 0, 0, 0, 0, mem_sym, mod_alias_sym)
                ast_commit_kids(id, mark)
                if m_targs != 0 { ast_set_targs(id, m_targs >> 16, m_targs & 0xFFFF) }
                expr = id
            } else {
                let fa = ast_new_sym(NK_FIELD_ACCESS, st, p_prev_end(), expr, 0, 0, 0, mem_sym, 0)
                if m_targs != 0 { ast_set_targs(fa, m_targs >> 16, m_targs & 0xFFFF) }
                expr = fa
            }
            continue
        }
        if k == TK_LBRACKET && g_tok_nl[g_p_pos] == 0 {
            if g_n_kind[expr] == NK_PATH && is_type_arg_brackets(g_n_sym0[expr]) {
                if g_n_sym0[expr] == SYM_VEC {
                    g_p_pos += 1
                    let targ = parse_type()
                    while p_eat(TK_COMMA) { let _ = parse_type() }
                    p_expect(TK_RBRACKET, "`]`")
                    expr = ast_new_sym(NK_INDEX, st, p_prev_end(), expr, targ, 0, 0, 0, 0)
                    continue
                }
                let targs = parse_type_args_brackets()
                if g_p_no_struct == 0 && g_tok_kind[g_p_pos] == TK_LBRACE && g_tok_nl[g_p_pos] == 0 && is_struct_lit_ahead() {
                    let name_sym: i64 = g_n_sym0[expr]
                    g_p_pos += 1
                    let mark = g_kid_stk.len()
                    while !p_at(TK_RBRACE) && !p_eof() {
                        if p_eat(TK_DOTDOT) {
                            let _rest = parse_expr()
                            let _ = p_eat(TK_COMMA)
                            break
                        }
                        let fst = p_start()
                        let fsym = p_ident_sym()
                        var fval: i64 = -1
                        if p_eat(TK_COLON) { fval = parse_expr() }
                        else { fval = ast_new_sym(NK_PATH, fst, p_prev_end(), 0, 0, 0, 0, fsym, fsym) }
                        g_kid_stk.push(ast_new_sym(NK_ARG, fst, p_prev_end(), fval, 0, 0, 0, fsym, 0))
                        if !p_eat(TK_COMMA) { break }
                    }
                    p_expect(TK_RBRACE, "`}`")
                    let id = ast_new_sym(NK_STRUCT_LIT, st, p_prev_end(), 0, 0, 0, 0, name_sym, 0)
                    ast_commit_kids(id, mark)
                    if targs != 0 { ast_set_targs(id, targs >> 16, targs & 0xFFFF) }
                    expr = id
                    continue
                }
                if targs != 0 { ast_set_targs(expr, targs >> 16, targs & 0xFFFF) }
                continue
            }
            g_p_pos += 1
            let saved = g_p_no_struct
            g_p_no_struct = 0
            let idx = parse_expr()
            g_p_no_struct = saved
            p_expect(TK_RBRACKET, "`]`")
            expr = ast_new_sym(NK_INDEX, st, p_prev_end(), expr, idx, 0, 0, 0, 0)
            continue
        }
        if k == TK_QUESTION {
            g_p_pos += 1
            expr = ast_new_sym(NK_TRY, st, p_prev_end(), expr, 0, 0, 0, 0, 0)
            continue
        }
        if k == TK_CATCH {
            g_p_pos += 1
            var bsym: i64 = 0
            if g_tok_kind[g_p_pos] == TK_IDENT && (p_peek_kind(1) == TK_FATARROW || p_peek_kind(1) == TK_LBRACE) {
                bsym = g_tok_sym[g_p_pos]
                g_p_pos += 1
                let _ = p_eat(TK_FATARROW)
            }
            let h = parse_expr()
            expr = ast_new_sym(NK_CATCH, st, p_prev_end(), expr, h, 0, 0, bsym, 0)
            continue
        }
        break
    }
    expr
}

fn p_is_type_tok_sym(sym: i64) -> bool {
    if sym <= 0 { return false }
    let c0 = sym_first(sym)
    if c0 >= 65 && c0 <= 90 { return true }
    (sym_flags(sym) & SYMF_TYPE_TOK) != 0
}

fn p_is_type_start_at(off: i64) -> bool {
    let k = p_peek_kind(off)
    if k == TK_IDENT {
        return p_is_type_tok_sym(p_peek_sym(off)) || p_peek_kind(off + 1) == TK_DOT
    }
    if k == TK_LPAREN {
        let k2 = p_peek_kind(off + 1)
        if k2 == TK_RPAREN { return true }
        return p_is_type_start_at(off + 1)
    }
    k == TK_DYN || k == TK_FN || k == TK_AMP || k == TK_SELF_UPPER
}

// Distinguish `Vec[u32].new()` / `Box[i64] { ... }` / `foo[i64](x)` from `nodes[i].field`!
fn is_type_arg_brackets(base_sym: i64) -> bool {
    let k1 = p_peek_kind(1)
    if k1 == TK_INT || k1 == TK_FLOAT || k1 == TK_STR || k1 == TK_CHAR || k1 == TK_MINUS {
        return false
    }
    let bc0 = sym_first(base_sym)
    let base_is_upper = bc0 >= 65 && bc0 <= 90
    if !base_is_upper {
        if !p_is_type_start_at(1) { return false }
    }
    var depth: i64 = 0
    var i: i64 = 0
    while true {
        let k = p_peek_kind(i)
        if k == TK_EOF { return false }
        if k == TK_LBRACKET { depth += 1 }
        else if k == TK_RBRACKET {
            depth -= 1
            if depth == 0 {
                let after = p_peek_kind(i + 1)
                if after == TK_DOT {
                    return base_is_upper
                }
                if after == TK_LBRACE {
                    if g_p_no_struct != 0 || !base_is_upper { return false }
                    return p_is_type_start_at(1)
                }
                if after == TK_LPAREN {
                    return p_is_type_start_at(1)
                }
                return false
            }
        } else if (k == TK_SEMI && depth == 1) || k == TK_EQ || k == TK_PLUS || k == TK_MINUS || k == TK_STAR || k == TK_SLASH {
            return false
        }
        i += 1
    }
    false
}

fn record_include_str(mid: i64, fpath: str, content: str) with fs.Read {
    let abs = fs.abs_path(fpath)
    var use_p: str = fpath
    if str.len(abs) > 0 { use_p = abs }
    let h = crypto.sha256_str(content)
    // Include paths may themselves contain newlines. Keep each digest paired
    // with exactly one path in the program cache key.
    let entry = str.concat(gmeta_escape(use_p), str.concat("|", h))
    let prev = g_mod_incs_str.get(mid)
    if str.len(prev) == 0 { g_mod_incs_str.set(mid, entry) }
    else { g_mod_incs_str.set(mid, str.concat(prev, str.concat("\n", entry))) }
}

fn resolve_include_str(rel: str, cur_dir: str, st: i64, en: i64) -> str with fs.Read {
    if fs.exists(rel) {
        let c = fs.read_text(rel)
        record_include_str(g_cur_parse_mod, rel, c)
        return c
    }
    if str.len(cur_dir) > 0 {
        let cand = fs.path_join(cur_dir, rel)
        if fs.exists(cand) {
            let c = fs.read_text(cand)
            record_include_str(g_cur_parse_mod, cand, c)
            return c
        }
    }
    diag_error("include_str_missing", str.concat("cannot read include_str file: ", rel), st, en, "")
    ""
}

fn expand_include_strs_range(start_id: i64, end_id: i64, cur_dir: str) with fs.Read {
    if g_p_has_include == 0 { return }
    var id: i64 = start_id
    while id < end_id {
        if g_n_kind[id] == NK_CALL && ast_clen(id) == 1 {
            let callee: i64 = g_n_i0[id]
            if callee >= 0 && g_n_kind[callee] == NK_PATH && g_n_sym0[callee] == SYM_INCLUDE_STR {
                let arg = ast_child(id, 0)
                let a0: i64 = g_n_i0[arg]
                if a0 >= 0 && g_n_kind[a0] == NK_LIT_STR {
                    let rel = ast_str0(a0)
                    let content = resolve_include_str(rel, cur_dir, g_n_start[id], g_n_end[id])
                    g_n_kind[id] = NK_LIT_STR
                    ast_set_lit0(id, content)
                }
            }
        }
        id += 1
    }
}

// Parse interpolated string raw body `"hello $name, 1+2=${1 + 2}!"` (O(N) over Bytes!)
fn parse_interp_str_node(raw: str, st: i64, en: i64) -> i64 {
    let rb = Bytes.from_str(raw)
    let n = rb.len()
    let mark = g_kid_stk.len()
    var lit = StringBuilder.with_capacity(64)
    var i: i64 = 0

    while i < n {
        let c = rb[i]
        if c == 92 && i + 1 < n { // escape
            let nc = rb[i + 1]
            if nc == 110 { lit.push_byte(10) }
            else if nc == 114 { lit.push_byte(13) }
            else if nc == 116 { lit.push_byte(9) }
            else if nc == 92 { lit.push_byte(92) }
            else if nc == 34 { lit.push_byte(34) }
            else if nc == 36 { lit.push_byte(36) }
            else if nc == 48 {
                diag_error(
                    "embedded_nul",
                    "string literal cannot contain NUL byte (`\\0`); `str` is NUL-terminated",
                    st, en,
                    "use `Bytes` (`Bytes.new()` + `.push(0)`) for binary data containing NUL bytes"
                )
            }
            else { lit.push_byte(nc) }
            i += 2
            continue
        }
        if c == 36 && i + 1 < n { // $
            let nc = rb[i + 1]
            if nc == 36 {
                lit.push_byte(36)
                i += 2
                continue
            }
            if nc == 123 { // ${expr}
                if lit.len() > 0 {
                    let s = lit.finish()
                    lit.clear()
                    g_kid_stk.push(ast_new_sym(NK_LIT_STR, st, en, 0, 0, 0, 0, ast_lit_put(s), 0))
                }
                i += 2
                let expr_st = i
                var depth: i64 = 1
                while i < n && depth > 0 {
                    let cc = rb[i]
                    if cc == 123 { depth += 1 }
                    else if cc == 125 { depth -= 1 }
                    if depth > 0 { i += 1 }
                }
                let expr_src = rb.slice_str(expr_st, i - expr_st)
                if i < n && rb[i] == 125 { i += 1 }
                let sub = parse_embedded_expr(expr_src, st)
                g_kid_stk.push(sub)
                continue
            }
            if (nc >= 65 && nc <= 90) || (nc >= 97 && nc <= 122) || nc == 95 { // $ident
                if lit.len() > 0 {
                    let s = lit.finish()
                    lit.clear()
                    g_kid_stk.push(ast_new_sym(NK_LIT_STR, st, en, 0, 0, 0, 0, ast_lit_put(s), 0))
                }
                i += 1
                let id_st = i
                while i < n {
                    let cc = rb[i]
                    if (cc >= 65 && cc <= 90) || (cc >= 97 && cc <= 122) || (cc >= 48 && cc <= 57) || cc == 95 {
                        i += 1
                    } else {
                        break
                    }
                }
                let id_sym = sym_intern_bytes(rb, id_st, i - id_st)
                g_kid_stk.push(ast_new_sym(NK_PATH, st, en, 0, 0, 0, 0, id_sym, id_sym))
                continue
            }
        }
        lit.push_byte(c)
        i += 1
    }
    if lit.len() > 0 {
        g_kid_stk.push(ast_new_sym(NK_LIT_STR, st, en, 0, 0, 0, 0, ast_lit_put(lit.finish()), 0))
    }
    let id = ast_new_sym(NK_INTERP_STR, st, en, 0, 0, 0, 0, 0, 0)
    ast_commit_kids(id, mark)
    id
}

// Parses a small expression string (used by `${expr}` interpolation) by saving & restoring token pools.
fn parse_embedded_expr(expr_src: str, span_off: i64) -> i64 {
    let saved_pos = g_p_pos
    let saved_no_struct = g_p_no_struct
    let saved_base = g_p_span_base
    let n = g_tok_kind.len()
    let nlits = g_lex_lits.len()
    var sv_kind = Vec.with_capacity(n)
    var sv_st = Vec.with_capacity(n)
    var sv_en = Vec.with_capacity(n)
    var sv_nl = Vec.with_capacity(n)
    var sv_iv = Vec.with_capacity(n)
    var sv_sym = Vec.with_capacity(n)
    var sv_tsym = Vec.with_capacity(n)
    var sv_lits = StrVec.with_capacity(nlits)
    var i: i64 = 0
    while i < n {
        sv_kind.push(g_tok_kind[i])
        sv_st.push(g_tok_start[i])
        sv_en.push(g_tok_end[i])
        sv_nl.push(g_tok_nl[i])
        sv_iv.push(g_tok_int[i])
        sv_sym.push(g_tok_sym[i])
        sv_tsym.push(g_tok_tag_sym[i])
        i += 1
    }
    i = 0
    while i < nlits {
        sv_lits.push(g_lex_lits.get(i))
        i += 1
    }

    lex_source(expr_src)
    g_p_pos = 0
    g_p_no_struct = 0
    g_p_span_base = span_off
    let res = parse_expr()

    // Restore token stream
    tok_init()
    g_tok_sym.clear()
    g_tok_tag_sym.clear()
    g_lex_lits.clear()
    i = 0
    while i < nlits {
        g_lex_lits.push(sv_lits.get(i))
        i += 1
    }
    i = 0
    while i < n {
        lex_push(sv_kind[i], sv_st[i], sv_en[i], sv_nl[i], sv_iv[i], sv_sym[i], sv_tsym[i])
        i += 1
    }
    g_p_pos = saved_pos
    g_p_no_struct = saved_no_struct
    g_p_span_base = saved_base
    res
}

fn parse_primary() -> i64 {
    let st = p_start()
    let k = g_tok_kind[g_p_pos]

    // Most common case first: identifier / path / struct literal / html|ui view
    if k == TK_IDENT {
        let name_sym: i64 = g_tok_sym[g_p_pos]
        if name_sym == SYM_INCLUDE_STR { g_p_has_include = 1 }
        if g_p_in_handler > 0 && name_sym == SYM_ABORT && p_peek_kind(1) != TK_LPAREN &&
            p_peek_kind(1) != TK_DOT && g_p_pos + 1 < g_tok_nl.len() && g_tok_nl[g_p_pos + 1] == 0
        {
            let nk1 = p_peek_kind(1)
            if nk1 != TK_RBRACE && nk1 != TK_SEMI && nk1 != TK_COMMA &&
                nk1 != TK_RPAREN && nk1 != TK_EQ && nk1 != TK_COLON
            {
                g_p_pos += 1
                let val = parse_expr()
                let callee = ast_new_sym(NK_PATH, st, p_prev_end(), 0, 0, 0, 0, SYM_ABORT, SYM_ABORT)
                let mark = g_kid_stk.len()
                g_kid_stk.push(ast_new_sym(NK_ARG, g_n_start[val], g_n_end[val], val, PM_READ, 0, 0, 0, 0))
                let cid = ast_new_sym(NK_CALL, st, p_prev_end(), callee, 0, 0, 0, 0, 0)
                ast_commit_kids(cid, mark)
                return cid
            }
        }
        // Unified View DSL: `html { ... }` or `ui { ... }`
        if p_peek_kind(1) == TK_LBRACE && (name_sym == SYM_HTML || name_sym == SYM_UI) {
            let vkind = if name_sym == SYM_UI { VIEW_UI } else { VIEW_HTML }
            g_p_has_view = 1
            g_p_pos += 2
            let mark = g_kid_stk.len()
            parse_view_nodes_into()
            let en = p_expect(TK_RBRACE, "`}`")
            let id = ast_new_sym(NK_VIEW, st, en, vkind, 0, 0, 0, 0, 0)
            ast_commit_kids(id, mark)
            return id
        }
        g_p_pos += 1
        // Struct literal `Name { field: expr, ... }`
        if g_p_no_struct == 0 && g_tok_kind[g_p_pos] == TK_LBRACE && g_tok_nl[g_p_pos] == 0 && is_struct_lit_ahead() {
            g_p_pos += 1
            let mark = g_kid_stk.len()
            while !p_at(TK_RBRACE) && !p_eof() {
                if p_eat(TK_DOTDOT) {
                    let _rest = parse_expr()
                    let _ = p_eat(TK_COMMA)
                    break
                }
                let fst = p_start()
                let fsym = p_ident_sym()
                var fval: i64 = -1
                if p_eat(TK_COLON) {
                    fval = parse_expr()
                } else {
                    fval = ast_new_sym(NK_PATH, fst, p_prev_end(), 0, 0, 0, 0, fsym, fsym)
                }
                g_kid_stk.push(ast_new_sym(NK_ARG, fst, p_prev_end(), fval, 0, 0, 0, fsym, 0))
                if !p_eat(TK_COMMA) { break }
            }
            p_expect(TK_RBRACE, "`}`")
            let id = ast_new_sym(NK_STRUCT_LIT, st, p_prev_end(), 0, 0, 0, 0, name_sym, 0)
            ast_commit_kids(id, mark)
            return id
        }
        return ast_new_sym(NK_PATH, st, p_prev_end(), 0, 0, 0, 0, name_sym, name_sym)
    }

    if k == TK_INT {
        let v = g_tok_int[g_p_pos]
        let sf = g_tok_tag_sym[g_p_pos]
        g_p_pos += 1
        return ast_new_sym(NK_LIT_INT, st, p_prev_end(), v, 0, 0, 0, 0, sf)
    }
    if k == TK_STR {
        let s = p_text()
        g_p_pos += 1
        return ast_new_sym(NK_LIT_STR, st, p_prev_end(), 0, 0, 0, 0, ast_lit_put(s), 0)
    }
    if k == TK_TRUE {
        g_p_pos += 1
        return ast_new_sym(NK_LIT_BOOL, st, p_prev_end(), 1, 0, 0, 0, SYM_TRUE, 0)
    }
    if k == TK_FALSE {
        g_p_pos += 1
        return ast_new_sym(NK_LIT_BOOL, st, p_prev_end(), 0, 0, 0, 0, SYM_FALSE, 0)
    }
    if k == TK_SELF_LOWER || k == TK_SELF_UPPER {
        let name_sym: i64 = g_tok_sym[g_p_pos]
        g_p_pos += 1
        if g_p_no_struct == 0 && g_tok_kind[g_p_pos] == TK_LBRACE && g_tok_nl[g_p_pos] == 0 && is_struct_lit_ahead() {
            g_p_pos += 1
            let mark = g_kid_stk.len()
            while !p_at(TK_RBRACE) && !p_eof() {
                if p_eat(TK_DOTDOT) {
                    let _rest = parse_expr()
                    let _ = p_eat(TK_COMMA)
                    break
                }
                let fst = p_start()
                let fsym = p_ident_sym()
                var fval: i64 = -1
                if p_eat(TK_COLON) { fval = parse_expr() }
                else { fval = ast_new_sym(NK_PATH, fst, p_prev_end(), 0, 0, 0, 0, fsym, fsym) }
                g_kid_stk.push(ast_new_sym(NK_ARG, fst, p_prev_end(), fval, 0, 0, 0, fsym, 0))
                if !p_eat(TK_COMMA) { break }
            }
            p_expect(TK_RBRACE, "`}`")
            let id = ast_new_sym(NK_STRUCT_LIT, st, p_prev_end(), 0, 0, 0, 0, name_sym, 0)
            ast_commit_kids(id, mark)
            return id
        }
        return ast_new_sym(NK_PATH, st, p_prev_end(), 0, 0, 0, 0, name_sym, name_sym)
    }
    if k == TK_FLOAT {
        let bits = g_tok_int[g_p_pos]
        let raw = p_text()
        let sf = g_tok_tag_sym[g_p_pos]
        g_p_pos += 1
        return ast_new_sym(NK_LIT_FLOAT, st, p_prev_end(), bits, 0, 0, 0, ast_lit_put(raw), sf)
    }
    if k == TK_CHAR {
        let v = g_tok_int[g_p_pos]
        g_p_pos += 1
        return ast_new_sym(NK_LIT_CHAR, st, p_prev_end(), v, 0, 0, 0, 0, 0)
    }
    if k == TK_BYTE {
        let v = g_tok_int[g_p_pos]
        g_p_pos += 1
        return ast_new_sym(NK_LIT_BYTE, st, p_prev_end(), v, 0, 0, 0, 0, 0)
    }
    if k == TK_INTERP {
        let raw = p_text()
        let en = p_end()
        g_p_pos += 1
        return parse_interp_str_node(raw, st, en)
    }
    if k == TK_BSTR {
        let s = p_text()
        g_p_pos += 1
        return ast_new_sym(NK_LIT_BSTR, st, p_prev_end(), 0, 0, 0, 0, ast_lit_put(s), 0)
    }
    if k == TK_CSTR {
        let s = p_text()
        g_p_pos += 1
        return ast_new_sym(NK_LIT_CSTR, st, p_prev_end(), 0, 0, 0, 0, ast_lit_put(s), 0)
    }
    if k == TK_TAGSTR {
        let body = p_text()
        let tag_sym = g_tok_tag_sym[g_p_pos]
        let has_i = g_tok_int[g_p_pos]
        g_p_pos += 1
        return ast_new_sym(NK_LIT_TAGSTR, st, p_prev_end(), has_i, 0, 0, 0, ast_lit_put(body), tag_sym)
    }

    // Control flow expressions
    if k == TK_IF { return parse_if_expr() }
    if k == TK_MATCH { return parse_match_expr() }
    if k == TK_WHILE { return parse_while_expr() }
    if k == TK_LOOP {
        g_p_pos += 1
        let body = parse_block()
        return ast_new_sym(NK_LOOP, st, p_prev_end(), body, 0, 0, 0, 0, 0)
    }
    if k == TK_FOR { return parse_for_expr() }
    if k == TK_LBRACE {
        // Empty map literal `{:}`
        if p_peek_kind(1) == TK_COLON && p_peek_kind(2) == TK_RBRACE {
            g_p_pos += 3
            return ast_new_sym(NK_ARRAY_LIT, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
        }
        // Map literal `{"k": v, ...}`
        if p_peek_kind(1) == TK_STR && p_peek_kind(2) == TK_COLON {
            g_p_pos += 1
            let mark = g_kid_stk.len()
            while !p_at(TK_RBRACE) && !p_eof() {
                g_kid_stk.push(parse_expr())
                p_expect(TK_COLON, "`:`")
                g_kid_stk.push(parse_expr())
                if !p_eat(TK_COMMA) { break }
            }
            p_expect(TK_RBRACE, "`}`")
            let id = ast_new_sym(NK_ARRAY_LIT, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
            ast_commit_kids(id, mark)
            return id
        }
        return parse_trailing_closure_block()
    }
    if k == TK_RETURN {
        g_p_pos += 1
        var val: i64 = -1
        if !p_stmt_break() && can_start_expr() { val = parse_expr() }
        return ast_new_sym(NK_RETURN, st, p_prev_end(), val, 0, 0, 0, 0, 0)
    }
    if k == TK_BREAK {
        g_p_pos += 1
        var val: i64 = -1
        if !p_stmt_break() && can_start_expr() { val = parse_expr() }
        return ast_new_sym(NK_BREAK, st, p_prev_end(), val, 0, 0, 0, 0, 0)
    }
    if k == TK_CONTINUE {
        g_p_pos += 1
        return ast_new_sym(NK_CONTINUE, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
    }
    if k == TK_THROW {
        g_p_pos += 1
        let val = parse_expr()
        return ast_new_sym(NK_THROW, st, p_prev_end(), val, 0, 0, 0, 0, 0)
    }
    if k == TK_BECOME {
        g_p_pos += 1
        g_ast_become_cnt += 1
        let call = parse_expr()
        return ast_new_sym(NK_BECOME, st, p_prev_end(), call, 0, 0, 0, 0, 0)
    }
    if k == TK_TRY {
        g_p_pos += 1
        let inner = parse_expr()
        return ast_new_sym(NK_TRY, st, p_prev_end(), inner, 0, 0, 0, 0, 0)
    }
    if k == TK_COMPTIME {
        g_p_pos += 1
        if g_tok_kind[g_p_pos] == TK_FOR { g_ast_has_comptime_for = 1 }
        let inner = parse_expr()
        return ast_new_sym(NK_COMPTIME, st, p_prev_end(), inner, 0, 0, 0, 0, 0)
    }
    if k == TK_WITH { return parse_with_expr() }
    if k == TK_HANDLE { return parse_handle_expr() }

    // Closure `|a, b| body` or `|| body`
    if k == TK_PIPE || k == TK_PIPEPIPE {
        return parse_closure_expr()
    }

    // Parenthesized expr or tuple
    if k == TK_LPAREN {
        g_p_pos += 1
        let saved = g_p_no_struct
        g_p_no_struct = 0
        if p_eat(TK_RPAREN) {
            g_p_no_struct = saved
            return ast_new_sym(NK_TUPLE, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
        }
        let first = parse_expr()
        if p_eat(TK_COMMA) {
            let mark = g_kid_stk.len()
            g_kid_stk.push(first)
            while !p_at(TK_RPAREN) && !p_eof() {
                g_kid_stk.push(parse_expr())
                if !p_eat(TK_COMMA) { break }
            }
            g_p_no_struct = saved
            p_expect(TK_RPAREN, "`)`")
            let id = ast_new_sym(NK_TUPLE, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
            ast_commit_kids(id, mark)
            return id
        }
        g_p_no_struct = saved
        p_expect(TK_RPAREN, "`)`")
        return first
    }

    // Array literal `[a, b, c]` or list comprehension `[expr for x in iter]`
    if k == TK_LBRACKET {
        g_p_pos += 1
        let saved = g_p_no_struct
        g_p_no_struct = 0
        let mark = g_kid_stk.len()
        while !p_at(TK_RBRACKET) && !p_eof() {
            g_kid_stk.push(parse_expr())
            if p_eat(TK_FOR) {
                let _p = parse_pattern()
                let _ = p_eat(TK_IN)
                let _it = parse_expr()
                if p_eat(TK_IF) { let _c = parse_expr() }
                break
            }
            if !p_eat(TK_COMMA) { break }
        }
        g_p_no_struct = saved
        p_expect(TK_RBRACKET, "`]`")
        let id = ast_new_sym(NK_ARRAY_LIT, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
        ast_commit_kids(id, mark)
        return id
    }

    // Shorthand enum literal `.Variant`, `.Variant(args)`, or `.Variant { f: v }`
    if k == TK_DOT {
        g_p_pos += 1
        let vsym = p_ident_sym()
        if g_p_no_struct == 0 && g_tok_kind[g_p_pos] == TK_LBRACE && g_tok_nl[g_p_pos] == 0 && is_struct_lit_ahead() {
            g_p_pos += 1
            let mark = g_kid_stk.len()
            while !p_at(TK_RBRACE) && !p_eof() {
                let fst = p_start()
                let fsym = p_ident_sym()
                var fval: i64 = -1
                if p_eat(TK_COLON) { fval = parse_expr() }
                else { fval = ast_new_sym(NK_PATH, fst, p_prev_end(), 0, 0, 0, 0, fsym, fsym) }
                g_kid_stk.push(ast_new_sym(NK_ARG, fst, p_prev_end(), fval, 0, 0, 0, fsym, 0))
                if !p_eat(TK_COMMA) { break }
            }
            p_expect(TK_RBRACE, "`}`")
            let id = ast_new_sym(NK_STRUCT_LIT, st, p_prev_end(), 0, 0, 0, 0, vsym, 0)
            ast_commit_kids(id, mark)
            return id
        }
        return ast_new_sym(NK_PATH, st, p_prev_end(), 0, 0, 0, 0, vsym, vsym)
    }

    // Module alias `test.assert_eq(...)` when `use std.test` is in scope
    if k == TK_TEST && p_peek_kind(1) == TK_DOT {
        g_p_pos += 1
        return ast_new_sym(NK_PATH, st, p_prev_end(), 0, 0, 0, 0, SYM_TEST, SYM_TEST)
    }

    diag_error("expected_expr", "expected expression", st, p_end(), "")
    p_bump()
    ast_new_sym(NK_LIT_INT, st, p_prev_end(), 0, 0, 0, 0, 0, 0)
}

fn is_struct_lit_ahead() -> bool {
    let k1 = p_peek_kind(1)
    if k1 == TK_RBRACE { return true }
    if k1 == TK_IDENT {
        let k2 = p_peek_kind(2)
        return k2 == TK_COLON || k2 == TK_COMMA || k2 == TK_RBRACE
    }
    false
}

fn parse_if_expr() -> i64 {
    let st = p_start()
    p_expect(TK_IF, "`if`")
    let saved = g_p_no_struct
    g_p_no_struct = 1
    let cond = parse_expr()
    g_p_no_struct = saved
    let then_b = parse_block()
    var else_e: i64 = -1
    if p_eat(TK_ELSE) {
        if p_at(TK_IF) { else_e = parse_if_expr() }
        else { else_e = parse_block() }
    }
    ast_new_sym(NK_IF, st, p_prev_end(), cond, then_b, else_e, 0, 0, 0)
}

fn parse_match_expr() -> i64 {
    let st = p_start()
    p_expect(TK_MATCH, "`match`")
    let saved = g_p_no_struct
    g_p_no_struct = 1
    let scrut = parse_expr()
    g_p_no_struct = saved
    p_expect(TK_LBRACE, "`{`")
    let mark = g_kid_stk.len()
    while !p_at(TK_RBRACE) && !p_eof() {
        let loop_pos = g_p_pos
        let ast_st = p_start()
        let pat = parse_pattern()
        var guard: i64 = -1
        if p_eat(TK_IF) { guard = parse_expr() }
        p_expect(TK_FATARROW, "`=>`")
        let body = parse_expr()
        let _ = p_eat(TK_COMMA)
        g_kid_stk.push(ast_new_sym(NK_MATCH_ARM, ast_st, p_prev_end(), pat, guard, body, 0, 0, 0))
        if g_p_pos == loop_pos { p_bump() }
    }
    let en = p_expect(TK_RBRACE, "`}`")
    let id = ast_new_sym(NK_MATCH, st, en, scrut, 0, 0, 0, 0, 0)
    ast_commit_kids(id, mark)
    id
}

fn parse_while_expr() -> i64 {
    let st = p_start()
    p_expect(TK_WHILE, "`while`")
    let saved = g_p_no_struct
    g_p_no_struct = 1
    let cond = parse_expr()
    g_p_no_struct = saved
    let body = parse_block()
    ast_new_sym(NK_WHILE, st, p_prev_end(), cond, body, 0, 0, 0, 0)
}

fn parse_for_expr() -> i64 {
    let st = p_start()
    p_expect(TK_FOR, "`for`")
    let _ = p_eat(TK_TAKE)
    let pat = parse_pattern()
    var vsym: i64 = SYM_UNDERSCORE
    if g_n_kind[pat] == NK_PAT_IDENT { vsym = g_n_sym0[pat] }
    var pat2: i64 = -1
    var vsym2: i64 = 0
    if p_eat(TK_COMMA) {
        pat2 = parse_pattern()
        if g_n_kind[pat2] == NK_PAT_IDENT { vsym2 = g_n_sym0[pat2] }
    }
    p_expect(TK_IN, "`in`")
    let saved = g_p_no_struct
    g_p_no_struct = 1
    let iter = parse_expr()
    g_p_no_struct = saved
    let body = parse_block()
    ast_new_sym(NK_FOR, st, p_prev_end(), iter, body, pat, pat2, vsym, vsym2)
}

fn is_builtin_with_handler(h: i64) -> bool {
    if h < 0 || g_n_kind[h] != NK_METHOD_CALL { return false }
    let r: i64 = g_n_i0[h]
    if r < 0 || g_n_kind[r] != NK_PATH { return false }
    let rsym: i64 = g_n_sym0[r]
    if rsym == SYM_ARENA || rsym == SYM_SIM { return true }
    if rsym == SYM_TASK && g_n_sym0[h] == SYM_DETERMINISTIC { return true }
    false
}

fn is_memfs_with_handler(h: i64) -> bool {
    if h < 0 { return false }
    let k: i64 = g_n_kind[h]
    if k == NK_PATH { return g_n_sym0[h] == SYM_MEMFS }
    if k == NK_FIELD_ACCESS { return g_n_sym0[h] == SYM_MEMFS }
    if k == NK_METHOD_CALL {
        let r: i64 = g_n_i0[h]
        let m: i64 = g_n_sym0[h]
        if r >= 0 && g_n_kind[r] == NK_PATH {
            let rsym: i64 = g_n_sym0[r]
            if rsym == SYM_MEMFS { return true }
            if rsym == SYM_FS && (m == SYM_MEMORY || m == SYM_MEMFS) { return true }
        }
        if r >= 0 && g_n_kind[r] == NK_FIELD_ACCESS && g_n_sym0[r] == SYM_MEMFS {
            return true
        }
    }
    false
}

fn parse_with_expr() -> i64 {
    let st = p_start()
    p_expect(TK_WITH, "`with`")
    let saved = g_p_no_struct
    g_p_no_struct = 1
    let mark = g_kid_stk.len()
    while !p_at(TK_LBRACE) && !p_eof() {
        let h = parse_expr()
        if !is_builtin_with_handler(h) { g_p_has_user_effects = 1 }
        if is_memfs_with_handler(h) { g_p_has_memfs = 1 }
        g_kid_stk.push(h)
        if !p_eat(TK_COMMA) { break }
    }
    g_p_no_struct = saved
    let body = parse_block()
    let id = ast_new_sym(NK_WITH, st, p_prev_end(), body, 0, 0, 0, 0, 0)
    ast_commit_kids(id, mark)
    id
}

fn is_trailing_closure_ahead() -> bool {
    if !p_at(TK_LBRACE) { return false }
    var i: i64 = 1
    var limit: i64 = 0
    while limit < 12 {
        let k = p_peek_kind(i)
        if k == TK_EOF || k == TK_RBRACE || k == TK_SEMI { return false }
        if k == TK_FATARROW { return true }
        i += 1
        limit += 1
    }
    false
}

fn parse_trailing_closure_block() -> i64 {
    let st = p_start()
    if !is_trailing_closure_ahead() {
        return parse_block()
    }
    p_expect(TK_LBRACE, "`{`")
    let pmark = g_kid_stk.len()
    while !p_at(TK_FATARROW) && !p_eof() {
        let pst = p_start()
        var mode = PM_READ
        if p_eat(TK_MUT) { mode = PM_MUT }
        else if p_eat(TK_TAKE) { mode = PM_TAKE }
        let pat = parse_pattern()
        var psym: i64 = SYM_UNDERSCORE
        if g_n_kind[pat] == NK_PAT_IDENT { psym = g_n_sym0[pat] }
        var pty: i64 = -1
        if p_eat(TK_COLON) { pty = parse_type() }
        g_kid_stk.push(ast_new_sym(NK_PARAM, pst, p_prev_end(), mode, pty, 0, 0, psym, 0))
        if !p_eat(TK_COMMA) { break }
    }
    p_expect(TK_FATARROW, "`=>`")
    let smark = g_kid_stk.len()
    var tail: i64 = -1
    while !p_at(TK_RBRACE) && !p_eof() {
        let loop_pos = g_p_pos
        if p_eat(TK_SEMI) { continue }
        let k = g_tok_kind[g_p_pos]
        if k == TK_LET || k == TK_VAR || k == TK_DEFER || k == TK_ERRDEFER || k == TK_CHECK || k == TK_USE ||
            (k == TK_IDENT && g_tok_sym[g_p_pos] == SYM_ASSERT)
        {
            g_kid_stk.push(parse_stmt())
            let _ = p_eat(TK_SEMI)
        } else {
            let e = parse_expr()
            if p_eat(TK_SEMI) {
                g_kid_stk.push(ast_new_sym(NK_STMT_EXPR, g_n_start[e], p_prev_end(), e, 0, 0, 0, 0, 0))
            } else if p_at(TK_RBRACE) {
                tail = e
                break
            } else {
                g_kid_stk.push(ast_new_sym(NK_STMT_EXPR, g_n_start[e], g_n_end[e], e, 0, 0, 0, 0, 0))
            }
        }
        if g_p_pos == loop_pos { p_bump() }
    }
    let en = p_expect(TK_RBRACE, "`}`")
    let blk = ast_new_sym(NK_BLOCK, st, en, tail, 0, 0, 0, 0, 0)
    ast_commit_kids(blk, smark)
    let id = ast_new_sym(NK_CLOSURE, st, en, blk, 0, 0, 0, 0, 0)
    ast_commit_kids(id, pmark)
    id
}

fn parse_handler_body_into(owner_sym: i64) {
    p_expect(TK_LBRACE, "`{`")
    g_p_in_handler += 1
    while !p_at(TK_RBRACE) && !p_eof() {
        let loop_pos = g_p_pos
        if p_eat(TK_SEMI) || p_eat(TK_COMMA) { continue }
        if p_eat(TK_DOTDOT) { continue }
        let k = g_tok_kind[g_p_pos]
        if k == TK_LET || k == TK_VAR {
            g_kid_stk.push(parse_stmt())
            let _ = p_eat(TK_SEMI)
            continue
        }
        var mflags: i64 = parse_item_attrs() & 0xFFFF
        if p_eat(TK_PUB) { mflags = mflags | FN_PUB }
        while p_at_sym(SYM_ABORT) || p_at_sym(SYM_SYNC) || p_at_sym(SYM_CTL) ||
              p_at_sym(SYM_ONCE) || p_at_sym(SYM_MULTI) || p_at_sym(SYM_TAIL)
        {
            if p_at_sym(SYM_ABORT) { mflags = mflags | FN_ABORT }
            g_p_pos += 1
        }
        if p_at(TK_FN) {
            g_kid_stk.push(parse_fn_item(mflags, owner_sym))
            let _ = p_eat(TK_SEMI)
        } else {
            p_bump()
        }
        if g_p_pos == loop_pos { p_bump() }
    }
    g_p_in_handler -= 1
    p_expect(TK_RBRACE, "`}`")
}

fn parse_handle_expr() -> i64 {
    let st = p_start()
    p_expect(TK_HANDLE, "`handle`")
    let saved = g_p_no_struct
    g_p_no_struct = 1
    let body = parse_expr()
    g_p_no_struct = saved
    let mark = g_kid_stk.len()
    while p_eat(TK_WITH) {
        let hst = p_start()
        if p_at(TK_LBRACE) {
            let hmark = g_kid_stk.len()
            parse_handler_body_into(0)
            let hnode = ast_new_sym(NK_HANDLER, hst, p_prev_end(), 0, 0, 0, 0, 0, 0)
            ast_commit_kids(hnode, hmark)
            g_kid_stk.push(hnode)
        } else {
            let et = parse_type()
            let eff_sym: i64 = g_n_sym0[et]
            if p_at(TK_LBRACE) {
                let hmark = g_kid_stk.len()
                parse_handler_body_into(eff_sym)
                let hnode = ast_new_sym(NK_HANDLER, hst, p_prev_end(), 0, 0, 0, 0, 0, eff_sym)
                ast_commit_kids(hnode, hmark)
                g_kid_stk.push(hnode)
            } else {
                var hexpr = ast_new_sym(NK_PATH, hst, p_prev_end(), 0, 0, 0, 0, eff_sym, g_n_sym1[et])
                if p_at(TK_LPAREN) {
                    let amark = g_kid_stk.len()
                    parse_call_args_into()
                    let cid = ast_new_sym(NK_CALL, hst, p_prev_end(), hexpr, 0, 0, 0, 0, 0)
                    ast_commit_kids(cid, amark)
                    hexpr = cid
                }
                let hnode = ast_new_sym(NK_HANDLER, hst, p_prev_end(), 0, hexpr, 1, 0, 0, eff_sym)
                g_kid_stk.push(hnode)
            }
        }
    }
    let id = ast_new_sym(NK_HANDLE, st, p_prev_end(), body, 0, 0, 0, 0, 0)
    ast_commit_kids(id, mark)
    g_p_has_user_effects = 1
    id
}

fn parse_closure_expr() -> i64 {
    let st = p_start()
    let mark = g_kid_stk.len()
    if p_eat(TK_PIPEPIPE) {
        // zero params
    } else {
        p_expect(TK_PIPE, "`|`")
        let saved_pipe = g_p_no_pipe_type
        g_p_no_pipe_type = 1
        while !p_at(TK_PIPE) && !p_eof() {
            let pst = p_start()
            var mode = PM_READ
            if p_eat(TK_MUT) { mode = PM_MUT }
            else if p_eat(TK_TAKE) { mode = PM_TAKE }
            let psym = p_ident_sym()
            var pty: i64 = -1
            if p_eat(TK_COLON) { pty = parse_type() }
            g_kid_stk.push(ast_new_sym(NK_PARAM, pst, p_prev_end(), mode, pty, 0, 0, psym, 0))
            if !p_eat(TK_COMMA) { break }
        }
        g_p_no_pipe_type = saved_pipe
        p_expect(TK_PIPE, "`|`")
    }
    var ret_ty: i64 = -1
    if p_eat(TK_ARROW) { ret_ty = parse_type() }
    let body = parse_expr()
    let id = ast_new_sym(NK_CLOSURE, st, p_prev_end(), body, ret_ty, 0, 0, 0, 0)
    ast_commit_kids(id, mark)
    id
}

fn can_start_expr() -> bool {
    let k = g_tok_kind[g_p_pos]
    k == TK_INT || k == TK_FLOAT || k == TK_CHAR || k == TK_BYTE ||
        k == TK_STR || k == TK_INTERP || k == TK_BSTR || k == TK_CSTR ||
        k == TK_TAGSTR || k == TK_IDENT || k == TK_TRUE || k == TK_FALSE ||
        k == TK_SELF_LOWER || k == TK_SELF_UPPER || k == TK_DOT ||
        k == TK_LPAREN || k == TK_LBRACKET || k == TK_LBRACE ||
        k == TK_MINUS || k == TK_BANG || k == TK_TILDE || k == TK_TAKE ||
        k == TK_MUT || k == TK_IF || k == TK_MATCH || k == TK_FOR ||
        k == TK_WHILE || k == TK_LOOP || k == TK_TRY || k == TK_HANDLE ||
        k == TK_WITH || k == TK_COMPTIME || k == TK_RETURN ||
        k == TK_BECOME || k == TK_BREAK || k == TK_CONTINUE || k == TK_THROW ||
        k == TK_PIPE || k == TK_PIPEPIPE
}

// ---------------------------------------------------------------------------
// Unified View DSL Parser (`html { ... }` & `ui { ... }`)
// ---------------------------------------------------------------------------
fn parse_view_component_expr() -> i64 {
    let st = p_start()
    let nsym = p_ident_sym()
    var expr = ast_new_sym(NK_PATH, st, p_prev_end(), 0, 0, 0, 0, nsym, nsym)
    loop {
        if g_tok_kind[g_p_pos] == TK_DOT && g_tok_nl[g_p_pos] == 0 {
            g_p_pos += 1
            let msym = p_ident_sym()
            if g_tok_kind[g_p_pos] == TK_LPAREN && g_tok_nl[g_p_pos] == 0 {
                let mark = g_kid_stk.len()
                parse_call_args_into()
                let id = ast_new_sym(NK_METHOD_CALL, st, p_prev_end(), expr, 0, 0, 0, msym, 0)
                ast_commit_kids(id, mark)
                expr = id
            } else if g_p_no_struct == 0 && g_tok_kind[g_p_pos] == TK_LBRACE && g_tok_nl[g_p_pos] == 0 && is_struct_lit_ahead() && g_n_kind[expr] == NK_PATH {
                let mod_alias_sym: i64 = g_n_sym0[expr]
                g_p_pos += 1
                let mark = g_kid_stk.len()
                while !p_at(TK_RBRACE) && !p_eof() {
                    if p_eat(TK_DOTDOT) {
                        let _rest = parse_expr()
                        let _ = p_eat(TK_COMMA)
                        break
                    }
                    let fst = p_start()
                    let fsym = p_ident_sym()
                    var fval: i64 = -1
                    if p_eat(TK_COLON) { fval = parse_expr() }
                    else { fval = ast_new_sym(NK_PATH, fst, p_prev_end(), 0, 0, 0, 0, fsym, fsym) }
                    g_kid_stk.push(ast_new_sym(NK_ARG, fst, p_prev_end(), fval, 0, 0, 0, fsym, 0))
                    if !p_eat(TK_COMMA) { break }
                }
                p_expect(TK_RBRACE, "`}`")
                let id = ast_new_sym(NK_STRUCT_LIT, st, p_prev_end(), 0, 0, 0, 0, msym, mod_alias_sym)
                ast_commit_kids(id, mark)
                expr = id
            } else {
                expr = ast_new_sym(NK_FIELD_ACCESS, st, p_prev_end(), expr, 0, 0, 0, msym, 0)
            }
        } else if g_tok_kind[g_p_pos] == TK_LPAREN && g_tok_nl[g_p_pos] == 0 {
            let mark = g_kid_stk.len()
            parse_call_args_into()
            let id = ast_new_sym(NK_CALL, st, p_prev_end(), expr, 0, 0, 0, 0, 0)
            ast_commit_kids(id, mark)
            expr = id
        } else {
            break
        }
    }
    expr
}

fn parse_view_word_sym() -> i64 {
    let k = g_tok_kind[g_p_pos]
    var first_sym: i64 = 0
    var last_end: i64 = -1
    if tok_is_html_word(k) {
        first_sym = g_tok_sym[g_p_pos]
        last_end = g_tok_end[g_p_pos]
        g_p_pos += 1
    } else if k == TK_INT {
        first_sym = sym_intern_str(str.from_i64(g_tok_int[g_p_pos]))
        last_end = g_tok_end[g_p_pos]
        g_p_pos += 1
    } else {
        diag_error("expected_view_ident", "expected element, class, id, or attribute name", p_start(), p_end(), "")
        return 0
    }
    if !(g_tok_kind[g_p_pos] == TK_MINUS && g_tok_start[g_p_pos] == last_end) {
        return first_sym
    }
    var sb = StringBuilder.with_capacity(24)
    sb.push_str(sym_str(first_sym))
    while g_tok_kind[g_p_pos] == TK_MINUS && g_tok_start[g_p_pos] == last_end {
        sb.push_byte(45)
        last_end = g_tok_end[g_p_pos]
        g_p_pos += 1
        if g_tok_start[g_p_pos] == last_end {
            let nk = g_tok_kind[g_p_pos]
            if tok_is_html_word(nk) {
                sb.push_str(sym_str(g_tok_sym[g_p_pos]))
                last_end = g_tok_end[g_p_pos]
                g_p_pos += 1
            } else if nk == TK_INT {
                sb.push_i64(g_tok_int[g_p_pos])
                last_end = g_tok_end[g_p_pos]
                g_p_pos += 1
            } else {
                break
            }
        } else {
            break
        }
    }
    sym_intern_str(sb.finish())
}

fn parse_view_nodes_into() {
    while !p_at(TK_RBRACE) && !p_eof() {
        let loop_pos = g_p_pos
        if p_eat(TK_SEMI) { continue }
        let k = g_tok_kind[g_p_pos]
        if k == TK_IF {
            g_kid_stk.push(parse_view_if())
        } else if k == TK_FOR {
            g_kid_stk.push(parse_view_for())
        } else if k == TK_LET || k == TK_VAR {
            let s = parse_stmt()
            g_kid_stk.push(ast_new_sym(NK_VNODE_STMT, g_n_start[s], g_n_end[s], s, 0, 0, 0, 0, 0))
        } else if k == TK_AT {
            let st = p_start()
            g_p_pos += 1
            let ns = g_tok_sym[g_p_pos]
            if g_tok_kind[g_p_pos] == TK_IDENT && (ns == SYM_RAW || ns == SYM_CODE) && p_peek_kind(1) == TK_LPAREN {
                let is_code = ns == SYM_CODE
                g_p_pos += 2
                let saved = g_p_no_struct
                g_p_no_struct = 0
                let e = parse_expr()
                g_p_no_struct = saved
                let _ = p_eat(TK_COMMA)
                p_expect(TK_RPAREN, "`)`")
                if is_code {
                    g_kid_stk.push(ast_new_sym(NK_VNODE_CODE, st, p_prev_end(), e, 0, 0, 0, 0, 0))
                } else {
                    g_kid_stk.push(ast_new_sym(NK_VNODE_RAW, st, p_prev_end(), e, 0, 0, 0, 0, 0))
                }
            } else {
                let comp = parse_view_component_expr()
                g_kid_stk.push(ast_new_sym(NK_VNODE_COMP, st, p_prev_end(), comp, 0, 0, 0, 0, 0))
            }
        } else if k == TK_LBRACE {
            let st = p_start()
            g_p_pos += 1
            let saved = g_p_no_struct
            g_p_no_struct = 0
            let e = parse_expr()
            g_p_no_struct = saved
            p_expect(TK_RBRACE, "`}`")
            g_kid_stk.push(ast_new_sym(NK_VNODE_TEXT, st, p_prev_end(), e, 0, 0, 0, 0, 0))
        } else if k == TK_STR || k == TK_INTERP || k == TK_CSTR {
            let e = parse_primary()
            g_kid_stk.push(ast_new_sym(NK_VNODE_TEXT, g_n_start[e], g_n_end[e], e, 0, 0, 0, 0, 0))
        } else if k == TK_HASH || k == TK_DOT || k == TK_IDENT {
            g_kid_stk.push(parse_view_element())
        } else {
            diag_error("unexpected_view_token", "unexpected token inside view block", p_start(), p_end(), "")
            p_bump()
        }
        if g_p_pos == loop_pos { p_bump() }
    }
}

fn parse_view_if() -> i64 {
    let st = p_start()
    p_expect(TK_IF, "`if`")
    let saved = g_p_no_struct
    g_p_no_struct = 1
    let cond = parse_expr()
    g_p_no_struct = saved
    p_expect(TK_LBRACE, "`{`")
    let mark = g_kid_stk.len()
    parse_view_nodes_into()
    let then_n = g_kid_stk.len() - mark
    p_expect(TK_RBRACE, "`}`")

    if p_eat(TK_ELSE) {
        if p_at(TK_IF) {
            g_kid_stk.push(parse_view_if())
        } else {
            p_expect(TK_LBRACE, "`{`")
            parse_view_nodes_into()
            p_expect(TK_RBRACE, "`}`")
        }
    }
    let id = ast_new_sym(NK_VNODE_IF, st, p_prev_end(), cond, then_n, 0, 0, 0, 0)
    ast_commit_kids(id, mark)
    id
}

fn parse_view_for() -> i64 {
    let st = p_start()
    p_expect(TK_FOR, "`for`")
    let pat = parse_pattern()
    var vsym: i64 = SYM_UNDERSCORE
    if g_n_kind[pat] == NK_PAT_IDENT { vsym = g_n_sym0[pat] }
    if p_eat(TK_COMMA) { let _ = parse_pattern() }
    p_expect(TK_IN, "`in`")
    let saved = g_p_no_struct
    g_p_no_struct = 1
    let iter = parse_expr()
    g_p_no_struct = saved
    p_expect(TK_LBRACE, "`{`")
    let mark = g_kid_stk.len()
    parse_view_nodes_into()
    p_expect(TK_RBRACE, "`}`")
    let id = ast_new_sym(NK_VNODE_FOR, st, p_prev_end(), iter, pat, 0, 0, vsym, 0)
    ast_commit_kids(id, mark)
    id
}

fn parse_view_element() -> i64 {
    let st = p_start()
    var tag_sym: i64 = SYM_DIV
    var last_end: i64 = g_tok_start[g_p_pos]
    if !p_at(TK_HASH) && !p_at(TK_DOT) {
        tag_sym = parse_view_word_sym()
        last_end = g_tok_end[g_p_pos - 1]
    }

    var elem_id_sym: i64 = 0
    var cls_node: i64 = -1
    if g_tok_start[g_p_pos] == last_end && (p_at(TK_HASH) || p_at(TK_DOT)) {
        var cls_sb = StringBuilder.with_capacity(48)
        while g_tok_start[g_p_pos] == last_end && (p_at(TK_HASH) || p_at(TK_DOT)) {
            let is_hash = p_at(TK_HASH)
            g_p_pos += 1
            let wsym = parse_view_word_sym()
            last_end = g_tok_end[g_p_pos - 1]
            if is_hash {
                elem_id_sym = wsym
            } else if wsym != 0 {
                if cls_sb.len() > 0 { cls_sb.push_byte(32) }
                cls_sb.push_str(sym_str(wsym))
            }
        }
        if cls_sb.len() > 0 {
            cls_node = ast_new_sym(NK_LIT_STR, st, p_prev_end(), 0, 0, 0, 0, ast_lit_put(cls_sb.finish()), 0)
        }
    }

    let mark = g_kid_stk.len()
    var nattr: i64 = 0
    if g_tok_kind[g_p_pos] == TK_LPAREN && g_tok_nl[g_p_pos] == 0 {
        g_p_pos += 1
        let saved = g_p_no_struct
        g_p_no_struct = 0
        while !p_at(TK_RPAREN) && !p_eof() {
            let ast_st = p_start()
            let asym = parse_view_word_sym()
            if asym == 0 { p_bump(); continue }
            var aval: i64 = -1
            if p_eat(TK_COLON) || p_eat(TK_EQ) {
                aval = parse_expr()
            }
            g_kid_stk.push(ast_new_sym(NK_VATTR, ast_st, p_prev_end(), aval, 0, 0, 0, asym, 0))
            nattr += 1
            if !p_eat(TK_COMMA) { break }
        }
        g_p_no_struct = saved
        p_expect(TK_RPAREN, "`)`")
    }

    if g_tok_kind[g_p_pos] == TK_LBRACE && g_tok_nl[g_p_pos] == 0 {
        g_p_pos += 1
        parse_view_nodes_into()
        p_expect(TK_RBRACE, "`}`")
    }

    let id = ast_new_sym(NK_VNODE_ELEM, st, p_prev_end(), nattr, cls_node, 0, 0, tag_sym, elem_id_sym)
    ast_commit_kids(id, mark)
    id
}

// ---------------------------------------------------------------------------
// Top-Level Items
// ---------------------------------------------------------------------------
// Packed bitmask returned by `parse_item_attrs()`:
//   bits 0..9 : FN_* flags (FN_EXPORT, FN_INLINE, FN_NOINLINE, FN_COLD, FN_HOT)
//   bits 16.. : STRUCT_* flags shifted left by 16 (STRUCT_PACKED, STRUCT_VALUE)
fn parse_item_attrs() -> i64 {
    var mask: i64 = 0
    while p_at(TK_AT) || p_at(TK_ATBANG) {
        g_p_pos += 1
        let asym = p_ident_sym()
        if asym == SYM_EXPORT || asym == SYM_WASM {
            mask = mask | FN_EXPORT
        } else if asym == SYM_INLINE {
            if p_at(TK_LPAREN) {
                g_p_pos += 1
                let arg = p_ident_sym()
                if arg == SYM_NEVER { mask = mask | FN_NOINLINE }
                else { mask = mask | FN_INLINE }
                while !p_at(TK_RPAREN) && !p_eof() { p_bump() }
                let _ = p_eat(TK_RPAREN)
            } else {
                mask = mask | FN_INLINE
            }
            continue
        } else if asym == SYM_NOINLINE {
            mask = mask | FN_NOINLINE
        } else if asym == SYM_COLD {
            mask = mask | FN_COLD
        } else if asym == SYM_HOT {
            mask = mask | FN_HOT
        } else if asym == SYM_SERVER {
            mask = mask | FN_SERVER
            g_p_has_server = 1
        } else if asym == SYM_PACKED {
            mask = mask | (STRUCT_PACKED << 16)
        } else if asym == SYM_VALUE {
            mask = mask | (STRUCT_VALUE << 16)
        } else if asym == SYM_REPR && p_at(TK_LPAREN) {
            g_p_pos += 1
            while !p_at(TK_RPAREN) && !p_eof() {
                let ra = p_ident_sym()
                if ra == SYM_PACKED { mask = mask | (STRUCT_PACKED << 16) }
                else if ra == SYM_C_UPPER || ra == SYM_C_LOWER || ra == SYM_VALUE { mask = mask | (STRUCT_VALUE << 16) }
                if !p_eat(TK_COMMA) { break }
            }
            while !p_at(TK_RPAREN) && !p_eof() { p_bump() }
            let _ = p_eat(TK_RPAREN)
            continue
        } else if asym == SYM_DERIVE && p_at(TK_LPAREN) {
            g_p_pos += 1
            while !p_at(TK_RPAREN) && !p_eof() {
                let dst = p_start()
                let dsym = p_ident_sym()
                let den = p_prev_end()
                if dsym > 0 {
                    g_derive_syms.push(dsym)
                    g_derive_st.push(dst)
                    g_derive_en.push(den)
                    if dsym == SYM_JSON_CAP { g_ast_has_derive_json = 1 }
                }
                if !p_eat(TK_COMMA) { break }
            }
            while !p_at(TK_RPAREN) && !p_eof() { p_bump() }
            let _ = p_eat(TK_RPAREN)
            continue
        }
        if p_at(TK_LPAREN) { p_skip_balanced(TK_LPAREN, TK_RPAREN) }
        if p_at(TK_LBRACKET) { p_skip_balanced(TK_LBRACKET, TK_RBRACKET) }
    }
    mask
}

fn parse_import_paths(prefix: str) {
    let st = p_start()
    var sb = StringBuilder.with_capacity(48)
    sb.push_str(prefix)
    let seg = p_ident()
    if sb.len() > 0 { sb.push_byte(46) }
    sb.push_str(seg)
    while p_eat(TK_DOT) {
        if p_eat(TK_STAR) {
            g_kid_stk.push(ast_new_sym(NK_USE, st, p_prev_end(), USE_GLOB, 0, 0, 0, sym_intern_str(sb.finish()), SYM_STAR))
            return
        }
        if p_eat(TK_LBRACE) {
            let mod_pfx_sym = sym_intern_str(sb.finish())
            while !p_at(TK_RBRACE) && !p_eof() {
                let ist = p_start()
                if p_eat(TK_STAR) {
                    g_kid_stk.push(ast_new_sym(NK_USE, ist, p_prev_end(), USE_GLOB, 0, 0, 0, mod_pfx_sym, SYM_STAR))
                } else if p_eat(TK_SELF_LOWER) {
                    var al_sym: i64 = 0
                    if p_eat(TK_AS) { al_sym = p_ident_sym() }
                    g_kid_stk.push(ast_new_sym(NK_USE, ist, p_prev_end(), USE_MODULE, 0, 0, 0, mod_pfx_sym, al_sym))
                } else {
                    let ssym = p_ident_sym()
                    var spec_sym = ssym
                    if p_eat(TK_AS) {
                        let al = p_ident()
                        spec_sym = sym_intern_str(str.concat(sym_str(ssym), str.concat("=", al)))
                    }
                    g_kid_stk.push(ast_new_sym(NK_USE, ist, p_prev_end(), USE_SYMBOL, 0, 0, 0, mod_pfx_sym, spec_sym))
                }
                if !p_eat(TK_COMMA) { break }
            }
            p_expect(TK_RBRACE, "`}`")
            return
        }
        sb.push_byte(46)
        sb.push_str(p_ident())
    }
    var al_sym: i64 = 0
    if p_eat(TK_AS) { al_sym = p_ident_sym() }
    g_kid_stk.push(ast_new_sym(NK_USE, st, p_prev_end(), USE_AUTO, 0, 0, 0, sym_intern_str(sb.finish()), al_sym))
}

fn parse_fn_item(flags_in: i64, owner_sym: i64) -> i64 {
    let st = p_start()
    var flags = flags_in
    p_expect(TK_FN, "`fn`")
    let name_sym = p_ident_sym()
    let gp = parse_generic_params()

    // Parameter list
    p_expect(TK_LPAREN, "`(`")
    let mark = g_kid_stk.len()
    while !p_at(TK_RPAREN) && !p_eof() {
        let pst = p_start()
        var mode = PM_READ
        if p_eat(TK_MUT) { mode = PM_MUT }
        else if p_eat(TK_TAKE) { mode = PM_TAKE }
        if p_eat(TK_AMP) {
            if p_eat(TK_MUT) { mode = PM_MUT }
        }
        var is_self: i64 = 0
        var psym: i64 = 0
        if p_at(TK_SELF_LOWER) {
            psym = SYM_SELF
            is_self = 1
            g_p_pos += 1
            if p_at(TK_DOT) && p_peek_kind(1) == TK_LBRACE {
                g_p_pos += 1
                mode = PM_MUT
                p_skip_balanced(TK_LBRACE, TK_RBRACE)
            }
        } else {
            psym = p_ident_sym()
        }
        var pty: i64 = -1
        if p_eat(TK_COLON) { pty = parse_type() }
        if p_eat(TK_EQ) { let _ = parse_expr() }
        g_kid_stk.push(ast_new_sym(NK_PARAM, pst, p_prev_end(), mode, pty, is_self, 0, psym, 0))
        if !p_eat(TK_COMMA) { break }
    }
    p_expect(TK_RPAREN, "`)`")

    // Return type `-> T`
    var ret_ty: i64 = -1
    if p_eat(TK_ARROW) { ret_ty = parse_type() }

    // Throws / Effect clauses in either order
    var throws_ty: i64 = -1
    loop {
        if p_eat(TK_THROWS) {
            throws_ty = parse_type()
        } else if p_eat(TK_WITH) {
            if p_eat(TK_LPAREN) {
                while !p_at(TK_RPAREN) && !p_eof() {
                    let est = p_start()
                    let et = parse_type()
                    g_kid_stk.push(ast_new_sym(NK_CLAUSE_EFF, est, p_prev_end(), et, 0, 0, 0, g_n_sym0[et], 0))
                    if !p_eat(TK_COMMA) && !p_eat(TK_PLUS) { break }
                }
                p_expect(TK_RPAREN, "`)`")
            } else {
                let est = p_start()
                let et = parse_type()
                g_kid_stk.push(ast_new_sym(NK_CLAUSE_EFF, est, p_prev_end(), et, 0, 0, 0, g_n_sym0[et], 0))
                while p_eat(TK_PLUS) {
                    let est2 = p_start()
                    let et2 = parse_type()
                    g_kid_stk.push(ast_new_sym(NK_CLAUSE_EFF, est2, p_prev_end(), et2, 0, 0, 0, g_n_sym0[et2], 0))
                }
            }
        } else {
            break
        }
    }

    // Optional `where`, `requires`, `ensures`
    loop {
        if p_eat(TK_WHERE) {
            parse_where_clause(gp)
        } else if p_at_sym(SYM_REQUIRES) {
            let rst = p_start()
            g_p_pos += 1
            let saved = g_p_no_struct
            g_p_no_struct = 1
            let re = parse_coalesce()
            g_p_no_struct = saved
            flags = flags | FN_HAS_REQ
            g_kid_stk.push(ast_new_sym(NK_CLAUSE_REQ, rst, p_prev_end(), re, 0, 0, 0, 0, 0))
        } else if p_at_sym(SYM_ENSURES) {
            let est = p_start()
            g_p_pos += 1
            let saved = g_p_no_struct
            g_p_no_struct = 1
            let ee = parse_coalesce()
            g_p_no_struct = saved
            flags = flags | FN_HAS_ENS
            g_kid_stk.push(ast_new_sym(NK_CLAUSE_ENS, est, p_prev_end(), ee, 0, 0, 0, 0, 0))
        } else {
            break
        }
    }

    // Body: `{ ... }` OR `= expr` OR signature-only
    let b0 = g_ast_become_cnt
    var body: i64 = -1
    if p_at(TK_LBRACE) {
        body = parse_block()
    } else if p_eat(TK_EQ) {
        flags = flags | FN_EXPR_BODY
        body = parse_expr()
    }
    let id = ast_new_sym(NK_FN, st, p_prev_end(), flags, ret_ty, body, throws_ty, name_sym, owner_sym)
    ast_commit_kids(id, mark)
    if gp != 0 { ast_set_gparams(id, gp >> 16, gp & 0xFFFF) }
    if g_ast_become_cnt != b0 { g_ast_tail_fns.insert(id, 1) }
    id
}

fn parse_struct_item(is_pub: i64) -> i64 {
    let st = p_start()
    p_expect(TK_STRUCT, "`struct`")
    let name_sym = p_ident_sym()
    let gp = parse_generic_params()
    let mark = g_kid_stk.len()
    if p_eat(TK_LBRACE) {
        while !p_at(TK_RBRACE) && !p_eof() {
            let _ = parse_item_attrs()
            var fpub: i64 = 0
            if p_eat(TK_PUB) {
                fpub = 1
                if p_at(TK_LPAREN) { p_skip_balanced(TK_LPAREN, TK_RPAREN) }
            }
            let fst = p_start()
            let fsym = p_ident_sym()
            p_expect(TK_COLON, "`:`")
            let fty = parse_type()
            if p_eat(TK_EQ) { let _ = parse_expr() }
            g_kid_stk.push(ast_new_sym(NK_FIELD, fst, p_prev_end(), fty, fpub, 0, 0, fsym, 0))
            let _ = p_eat(TK_COMMA)
        }
        p_expect(TK_RBRACE, "`}`")
    } else if p_eat(TK_LPAREN) {
        var idx: i64 = 0
        while !p_at(TK_RPAREN) && !p_eof() {
            var fpub: i64 = 0
            if p_eat(TK_PUB) {
                fpub = 1
                if p_at(TK_LPAREN) { p_skip_balanced(TK_LPAREN, TK_RPAREN) }
            }
            let fst = p_start()
            let fty = parse_type()
            g_kid_stk.push(ast_new_sym(NK_FIELD, fst, p_prev_end(), fty, fpub, 0, 0, sym_intern_str(str.from_i64(idx)), 0))
            idx += 1
            if !p_eat(TK_COMMA) { break }
        }
        p_expect(TK_RPAREN, "`)`")
    }
    let id = ast_new_sym(NK_STRUCT, st, p_prev_end(), is_pub, 0, 0, 0, name_sym, 0)
    ast_commit_kids(id, mark)
    if gp != 0 && !(name_sym == SYM_VEC && ast_clen(id) == 0) {
        ast_set_gparams(id, gp >> 16, gp & 0xFFFF)
    }
    id
}

fn parse_enum_item(is_pub: i64) -> i64 {
    let st = p_start()
    p_expect(TK_ENUM, "`enum`")
    let name_sym = p_ident_sym()
    let gp = parse_generic_params()
    let mark = g_kid_stk.len()
    if p_eat(TK_LBRACE) {
        while !p_at(TK_RBRACE) && !p_eof() {
            let vst = p_start()
            let vsym = p_ident_sym()
            let fmark = g_kid_stk.len()
            if p_eat(TK_LPAREN) {
                var idx: i64 = 0
                while !p_at(TK_RPAREN) && !p_eof() {
                    let fst = p_start()
                    let fty = parse_type()
                    g_kid_stk.push(ast_new_sym(NK_FIELD, fst, p_prev_end(), fty, 0, 0, 0, sym_intern_str(str.from_i64(idx)), 0))
                    idx += 1
                    if !p_eat(TK_COMMA) { break }
                }
                p_expect(TK_RPAREN, "`)`")
            } else if p_eat(TK_LBRACE) {
                while !p_at(TK_RBRACE) && !p_eof() {
                    let fst = p_start()
                    let fsym = p_ident_sym()
                    p_expect(TK_COLON, "`:`")
                    let fty = parse_type()
                    g_kid_stk.push(ast_new_sym(NK_FIELD, fst, p_prev_end(), fty, 0, 0, 0, fsym, 0))
                    let _ = p_eat(TK_COMMA)
                }
                p_expect(TK_RBRACE, "`}`")
            }
            if p_eat(TK_EQ) { let _ = parse_expr() }
            let arity = g_kid_stk.len() - fmark
            let vid = ast_new_sym(NK_VARIANT, vst, p_prev_end(), arity, 0, 0, 0, vsym, 0)
            ast_commit_kids(vid, fmark)
            g_kid_stk.push(vid)
            let _ = p_eat(TK_COMMA)
        }
        p_expect(TK_RBRACE, "`}`")
    }
    let id = ast_new_sym(NK_ENUM, st, p_prev_end(), is_pub, 0, 0, 0, name_sym, 0)
    ast_commit_kids(id, mark)
    if gp != 0 { ast_set_gparams(id, gp >> 16, gp & 0xFFFF) }
    id
}

fn parse_item() -> i64 {
    let st = p_start()
    let drv_st_idx = g_derive_syms.len()
    let amask = parse_item_attrs()
    let drv_cnt = g_derive_syms.len() - drv_st_idx
    var flags: i64 = amask & 0xFFFF
    var sflags: i64 = (amask >> 16) & 0xFFFF
    var is_pub: i64 = 0
    if p_eat(TK_PUB) {
        is_pub = 1
        flags = flags | FN_PUB
        if p_at(TK_LPAREN) { p_skip_balanced(TK_LPAREN, TK_RPAREN) }
    }
    if p_eat(TK_COMPTIME) { flags = flags | FN_COMPTIME }
    if p_eat(TK_MUST) { flags = flags | FN_MUST }
    if p_eat(TK_COPY) { sflags = sflags | STRUCT_COPY }

    let k = g_tok_kind[g_p_pos]
    if k == TK_STRUCT {
        let sid = parse_struct_item(is_pub | sflags)
        if drv_cnt > 0 { ast_attach_derives(sid, drv_st_idx, drv_cnt) }
        return sid
    }
    if k == TK_ENUM {
        let eid = parse_enum_item(is_pub)
        if drv_cnt > 0 { ast_attach_derives(eid, drv_st_idx, drv_cnt) }
        return eid
    }
    if drv_cnt > 0 {
        diag_error(
            "invalid_derive",
            "`@derive` is only supported on `struct` and `enum` declarations",
            g_derive_st[drv_st_idx], g_derive_en[drv_st_idx + drv_cnt - 1],
            "attach `@derive(...)` to a `struct` or `enum`"
        )
    }
    if k == TK_FN { return parse_fn_item(flags, 0) }
    if k == TK_UNION {
        g_p_pos += 1
        let nsym = p_ident_sym()
        if p_at(TK_LBRACKET) { p_skip_balanced(TK_LBRACKET, TK_RBRACKET) }
        if p_at(TK_LBRACE) { p_skip_balanced(TK_LBRACE, TK_RBRACE) }
        return ast_new_sym(NK_STRUCT, st, p_prev_end(), is_pub, 0, 0, 0, nsym, 0)
    }
    if k == TK_TYPE {
        g_p_pos += 1
        let nsym = p_ident_sym()
        let gp = parse_generic_params()
        p_expect(TK_EQ, "`=`")
        let ty = parse_type()
        let id = ast_new_sym(NK_TYPE_ALIAS, st, p_prev_end(), ty, is_pub, 0, 0, nsym, 0)
        if gp != 0 { ast_set_gparams(id, gp >> 16, gp & 0xFFFF) }
        return id
    }
    if k == TK_CONST {
        g_p_pos += 1
        let nsym = p_ident_sym()
        var ty: i64 = -1
        if p_eat(TK_COLON) { ty = parse_type() }
        p_expect(TK_EQ, "`=`")
        let init_e = parse_expr()
        return ast_new_sym(NK_CONST, st, p_prev_end(), ty, init_e, is_pub, 0, nsym, 0)
    }
    // `static [mut] name: Ty = init`
    if k == TK_IDENT && g_tok_sym[g_p_pos] == SYM_STATIC {
        g_p_pos += 1
        var is_mut: i64 = 0
        if p_eat(TK_MUT) { is_mut = 1 }
        let nsym = p_ident_sym()
        var ty: i64 = -1
        if p_eat(TK_COLON) { ty = parse_type() }
        p_expect(TK_EQ, "`=`")
        let init_e = parse_expr()
        return ast_new_sym(NK_STATIC, st, p_prev_end(), ty, init_e, is_mut, is_pub, nsym, 0)
    }
    if k == TK_TEST {
        g_p_pos += 1
        var tname_lit: i64 = SYM_TEST
        if p_at(TK_STR) { tname_lit = ast_lit_put(p_text()); g_p_pos += 1 }
        let body = parse_block()
        return ast_new_sym(NK_TEST, st, p_prev_end(), body, 0, 0, 0, tname_lit, 0)
    }
    if k == TK_EFFECT {
        g_p_pos += 1
        let nsym = p_ident_sym()
        if p_at(TK_LBRACKET) { p_skip_balanced(TK_LBRACKET, TK_RBRACKET) }
        let mark = g_kid_stk.len()
        if p_eat(TK_LBRACE) {
            while !p_at(TK_RBRACE) && !p_eof() {
                let loop_pos = g_p_pos
                if p_eat(TK_SEMI) || p_eat(TK_COMMA) { continue }
                var op_flags: i64 = 0
                while p_at_sym(SYM_ONCE) || p_at_sym(SYM_MULTI) || p_at_sym(SYM_TAIL) ||
                      p_at_sym(SYM_ABORT) || p_at_sym(SYM_SYNC) || p_at_sym(SYM_CTL)
                {
                    if p_at_sym(SYM_ABORT) { op_flags = op_flags | FN_ABORT }
                    g_p_pos += 1
                }
                if p_at(TK_FN) {
                    g_kid_stk.push(parse_fn_item(op_flags, nsym))
                    let _ = p_eat(TK_SEMI)
                } else {
                    p_bump()
                }
                if g_p_pos == loop_pos { p_bump() }
            }
            p_expect(TK_RBRACE, "`}`")
        }
        let id = ast_new_sym(NK_EFFECT, st, p_prev_end(), is_pub, 0, 0, 0, nsym, 0)
        ast_commit_kids(id, mark)
        if ast_clen(id) > 0 && g_mod_is_std[g_cur_parse_mod] == 0 {
            g_p_has_user_effects = 1
        }
        return id
    }
    if k == TK_HANDLER {
        g_p_pos += 1
        var name: str = p_ident()
        while p_eat(TK_DOT) {
            name = str.concat(name, str.concat(".", p_ident()))
        }
        let hsym = sym_intern_str(name)
        if p_at(TK_LBRACKET) { p_skip_balanced(TK_LBRACKET, TK_RBRACKET) }
        let mark = g_kid_stk.len()
        if p_eat(TK_LPAREN) {
            while !p_at(TK_RPAREN) && !p_eof() {
                let pst = p_start()
                var mode = PM_READ
                if p_eat(TK_MUT) { mode = PM_MUT }
                else if p_eat(TK_TAKE) { mode = PM_TAKE }
                let psym = p_ident_sym()
                var pty: i64 = -1
                if p_eat(TK_COLON) { pty = parse_type() }
                if p_eat(TK_EQ) { let _ = parse_expr() }
                g_kid_stk.push(ast_new_sym(NK_PARAM, pst, p_prev_end(), mode, pty, 0, 0, psym, 0))
                if !p_eat(TK_COMMA) { break }
            }
            p_expect(TK_RPAREN, "`)`")
        }
        var eff_sym: i64 = 0
        if p_eat(TK_FOR) {
            let et = parse_type()
            eff_sym = g_n_sym0[et]
        }
        if p_eat(TK_WITH) { let _ = parse_effect_row_skip() }
        if p_at(TK_LBRACE) {
            parse_handler_body_into(eff_sym)
        }
        let id = ast_new_sym(NK_HANDLER, st, p_prev_end(), is_pub, 0, 0, 0, hsym, eff_sym)
        ast_commit_kids(id, mark)
        g_p_has_user_effects = 1
        return id
    }
    if k == TK_TRAIT {
        g_p_pos += 1
        g_ast_has_trait = 1
        let nsym = p_ident_sym()
        let gp = parse_generic_params()
        if p_eat(TK_COLON) { let _ = parse_type() }
        let mark = g_kid_stk.len()
        if p_eat(TK_LBRACE) {
            while !p_at(TK_RBRACE) && !p_eof() {
                let loop_pos = g_p_pos
                var mf: i64 = parse_item_attrs() & 0xFFFF
                if p_eat(TK_PUB) { mf = mf | FN_PUB }
                if p_eat(TK_MUST) { mf = mf | FN_MUST }
                if p_at(TK_FN) { g_kid_stk.push(parse_fn_item(mf, nsym)) }
                else { p_bump() }
                if g_p_pos == loop_pos { p_bump() }
            }
            p_expect(TK_RBRACE, "`}`")
        }
        let id = ast_new_sym(NK_TRAIT, st, p_prev_end(), is_pub, 0, 0, 0, nsym, 0)
        ast_commit_kids(id, mark)
        if gp != 0 { ast_set_gparams(id, gp >> 16, gp & 0xFFFF) }
        return id
    }
    if k == TK_IMPL {
        g_p_pos += 1
        let gp = parse_generic_params()
        let t1 = parse_type()
        var target_ty = t1
        var trait_ty: i64 = -1
        var target_sym: i64 = g_n_sym1[t1]
        var tr_sym: i64 = 0
        if p_eat(TK_FOR) {
            trait_ty = t1
            tr_sym = target_sym
            let t2 = parse_type()
            target_ty = t2
            target_sym = g_n_sym1[t2]
            g_ast_has_trait = 1
        }
        if p_eat(TK_WHERE) {
            parse_where_clause(gp)
        }
        let mark = g_kid_stk.len()
        if p_eat(TK_LBRACE) {
            while !p_at(TK_RBRACE) && !p_eof() {
                let loop_pos = g_p_pos
                var mf: i64 = parse_item_attrs() & 0xFFFF
                if p_eat(TK_PUB) { mf = mf | FN_PUB }
                if p_eat(TK_MUST) { mf = mf | FN_MUST }
                if p_at(TK_FN) { g_kid_stk.push(parse_fn_item(mf, target_sym)) }
                else { p_bump() }
                if g_p_pos == loop_pos { p_bump() }
            }
            p_expect(TK_RBRACE, "`}`")
        }
        let id = ast_new_sym(NK_IMPL, st, p_prev_end(), 0, 0, 0, 0, target_sym, tr_sym)
        ast_commit_kids(id, mark)
        if gp != 0 { ast_set_gparams(id, gp >> 16, gp & 0xFFFF) }
        if gp != 0 || ast_clen(target_ty) > 0 || trait_ty >= 0 {
            g_impl_target_ty.insert(id, target_ty)
        }
        if trait_ty >= 0 { g_impl_trait_ty.insert(id, trait_ty) }
        if ast_clen(target_ty) > 0 { g_ast_has_generic = 1 }
        return id
    }
    if k == TK_EXTERN {
        g_p_pos += 1
        var abi_sym: i64 = SYM_C_UPPER
        if p_at(TK_STR) { abi_sym = sym_intern_str(p_text()); g_p_pos += 1 }
        let mark = g_kid_stk.len()
        if p_eat(TK_LBRACE) {
            while !p_at(TK_RBRACE) && !p_eof() {
                let loop_pos = g_p_pos
                if p_eat(TK_PUB) {}
                if p_at(TK_FN) { g_kid_stk.push(parse_fn_item(FN_EXTERN, 0)) }
                else { p_bump() }
                if g_p_pos == loop_pos { p_bump() }
            }
            p_expect(TK_RBRACE, "`}`")
        } else if p_at(TK_FN) {
            g_kid_stk.push(parse_fn_item(FN_EXTERN, 0))
        }
        let id = ast_new_sym(NK_EXTERN, st, p_prev_end(), 0, 0, 0, 0, abi_sym, 0)
        ast_commit_kids(id, mark)
        return id
    }
    if k == TK_IDENT && g_tok_sym[g_p_pos] == SYM_BENCH {
        g_p_pos += 1
        if p_at(TK_STR) { g_p_pos += 1 }
        if p_at(TK_LBRACE) { p_skip_balanced(TK_LBRACE, TK_RBRACE) }
        return -1
    }

    diag_error("unexpected_token", str.concat("unexpected top-level token `", str.concat(p_text(), "`")), p_start(), p_end(), "")
    p_bump()
    -1
}

// Parse a single source file into the current AST pool (does NOT reset `g_n_*`!).
pub fn parse_file_into_ast(src: str, file_dir: str, span_base: i64) -> i64 {
    lex_source(src)
    let tc = tok_count()
    if g_lex_file_has_nul != 0 {
        var ti: i64 = 0
        while ti < tc {
            let tk: i64 = g_tok_kind[ti]
            if (tk == TK_STR || tk == TK_CSTR || tk == TK_BSTR) && g_tok_int[ti] != 0 {
                diag_error(
                    "embedded_nul",
                    "string literal cannot contain NUL byte (`\\0`); `str` is NUL-terminated",
                    span_base + g_tok_start[ti], span_base + g_tok_end[ti],
                    "use `Bytes` (`Bytes.new()` + `.push(0)`) for binary data containing NUL bytes"
                )
            }
            ti += 1
        }
    }
    ast_reserve(g_n_kind.len() + tc)
    g_p_pos = 0
    g_p_no_struct = 0
    g_p_span_base = span_base
    g_p_has_include = 0

    let mark = g_kid_stk.len()
    while !p_eof() {
        let loop_pos = g_p_pos
        if p_eat(TK_SEMI) { continue }
        if p_at(TK_USE) {
            g_p_pos += 1
            parse_import_paths("")
            let _ = p_eat(TK_SEMI)
            continue
        }
        let it = parse_item()
        if it >= 0 { g_kid_stk.push(it) }
        if g_p_pos == loop_pos { p_bump() }
    }
    let m = ast_new_sym(NK_MODULE, span_base, span_base + str.len(src), 0, 0, 0, 0, 0, 0)
    ast_commit_kids(m, mark)
    m
}

// ---------------------------------------------------------------------------
// Recursive Module Linker (Embedded `std.*` + Local Multi-File Project Imports)
// ---------------------------------------------------------------------------
fn item_def_sym(id: i64) -> i64 {
    let k: i64 = g_n_kind[id]
    if k == NK_FN || k == NK_STRUCT || k == NK_ENUM || k == NK_TYPE_ALIAS ||
        k == NK_CONST || k == NK_STATIC || k == NK_EFFECT || k == NK_TRAIT || k == NK_HANDLER
    {
        return g_n_sym0[id]
    }
    0
}

fn push_hex_u64(mut sb: StringBuilder, v: i64) {
    var sh: i64 = 60
    while sh >= 0 {
        let nib = (v >> sh) & 15
        if nib < 10 { sb.push_byte(48 + nib) }
        else { sb.push_byte(87 + nib) }
        sh -= 4
    }
}

// Deterministic 64-hex-char fingerprint for embedded std modules (already bound
// to the compiler image digest by `compiler_identity()` in `native_cache.grace`).
fn fast_std_hash64(canon: str, src: str) -> str {
    let b = Bytes.from_str(src)
    let n = b.len()
    let half = n / 2
    let h0 = b.slice_hash(0, n)
    let h1 = b.slice_hash(0, half) ^ (n * 0x9E3779B97F4A7C15)
    let h2 = b.slice_hash(half, n - half) ^ sym_intern_str(canon)
    let h3 = (h0 ^ (h1 * 0xBF58476D1CE4E5B9)) ^ (h2 * 0x94D049BB133111EB)
    var sb = StringBuilder.with_capacity(64)
    push_hex_u64(mut sb, h0)
    push_hex_u64(mut sb, h1)
    push_hex_u64(mut sb, h2)
    push_hex_u64(mut sb, h3)
    sb.finish()
}

fn resolve_local_module_path(use_path: str, entry_dir: str) -> str with fs.Read {
    // 1. Check `package.grace` dependencies (`use dep` / `use dep.submod`) and project `src/`
    let pkg_p = pkg_resolve_module_path(use_path, entry_dir)
    if str.len(pkg_p) > 0 { return pkg_p }

    // 2. Fallback to direct relative filesystem paths
    let rel_slashes = str.replace_all(use_path, ".", "/")
    let cand1 = str.concat(rel_slashes, ".grace")
    if fs.exists(cand1) { return cand1 }
    let cand1_mod = fs.path_join(rel_slashes, "mod.grace")
    if fs.exists(cand1_mod) { return cand1_mod }
    if str.len(entry_dir) > 0 {
        let cand2 = fs.path_join(entry_dir, cand1)
        if fs.exists(cand2) { return cand2 }
        let cand2_mod = fs.path_join(entry_dir, cand1_mod)
        if fs.exists(cand2_mod) { return cand2_mod }
        let parent = fs.path_parent(entry_dir)
        if str.len(parent) > 0 {
            let cand3 = fs.path_join(parent, cand1)
            if fs.exists(cand3) { return cand3 }
            let cand3_mod = fs.path_join(parent, cand1_mod)
            if fs.exists(cand3_mod) { return cand3_mod }
        }
    }
    ""
}

fn path_last_segment(path: str) -> str {
    let n = str.len(path)
    var i: i64 = n - 1
    while i >= 0 {
        if str.byte_at(path, i) == 46 {
            return str.slice(path, i + 1, n)
        }
        i -= 1
    }
    str.concat(path, "")
}

fn path_strip_last_segment(path: str) -> str {
    let n = str.len(path)
    var i: i64 = n - 1
    while i >= 0 {
        if str.byte_at(path, i) == 46 {
            return str.slice(path, 0, i)
        }
        i -= 1
    }
    ""
}

static mut g_link_span_cursor: i64 = 0
static mut g_link_allow_gmeta: i64 = 0
pub static mut g_link_platform: i64 = 0
static mut g_link_has_cycle: i64 = 0
static mut g_link_visiting: Vec = 0
static mut g_link_v_inited: i64 = 0

fn link_reset_visiting() {
    if g_link_v_inited == 1 {
        g_link_visiting.clear()
        return
    }
    g_link_visiting = Vec.with_capacity(64)
    g_link_v_inited = 1
}

fn link_set_visiting(mid: i64, val: i64) {
    while g_link_visiting.len() <= mid { g_link_visiting.push(0) }
    g_link_visiting[mid] = val
}

fn link_append_dep(mid: i64, dep_key: str) {
    let dlen = str.len(dep_key)
    if dlen == 0 { return }
    let prev = g_mod_deps_str.get(mid)
    let plen = str.len(prev)
    if plen == 0 {
        g_mod_deps_str.set(mid, dep_key)
        return
    }
    // Deduplicate comma-separated direct deps without allocating a StrVec
    var pos: i64 = 0
    while pos <= plen - dlen {
        let hit = str.find_from(prev, dep_key, pos)
        if hit < 0 { break }
        let ok_l = hit == 0 || str.byte_at(prev, hit - 1) == 44
        let end_p = hit + dlen
        let ok_r = end_p == plen || str.byte_at(prev, end_p) == 44
        if ok_l && ok_r { return }
        pos = hit + 1
    }
    g_mod_deps_str.set(mid, str.concat(prev, str.concat(",", dep_key)))
}

// Loads module `mod_path` if it exists (embedded `std.<name>` or local `.grace` file).
// Returns its `mod_id` (>= 0), or `-1` if `mod_path` is not a module.
fn ensure_module_loaded(request: str, entry_dir: str) -> i64 with fs.Read {
    let mod_path = platform_module(g_link_platform, request)
    if str.len(mod_path) == 0 { return -1 }
    // Fast O(1) cache hit BEFORE touching the filesystem or slicing `std.*`!
    if g_mod_by_key.contains(mod_path) {
        let ex = g_mod_by_key.get_or(mod_path, -1)
        if ex >= 0 && ex < g_link_visiting.len() && g_link_visiting[ex] == 1 { g_link_has_cycle = 1 }
        return ex
    }
    var is_std = false
    var canon: str = mod_path
    var fpath: str = ""
    var src: str = ""
    if str.starts_with(mod_path, "std.") {
        let rest = str.slice(mod_path, 4, str.len(mod_path))
        if str.find(rest, ".") >= 0 { return -1 } // `std.fs.foo` is a symbol, not a module!
        if !embedded_has_std(rest) { return -1 }
        is_std = true
        canon = str.concat("std.", rest)
        fpath = str.concat("std/", str.concat(rest, ".grace"))
        src = embedded_std_source(rest)
    } else {
        fpath = resolve_local_module_path(mod_path, entry_dir)
        if str.len(fpath) == 0 { return -1 }
        src = fs.read_text(fpath)
    }

    let mid = mod_register_module(canon)
    let src_hash = if is_std && g_link_allow_gmeta == 0 {
        fast_std_hash64(canon, src)
    } else {
        crypto.sha256_str(src)
    }
    mod_set_fpath(mid, fpath)
    g_mod_src_hash.set(mid, src_hash)
    link_set_visiting(mid, 1)

    // Legacy interface clients only. CLI checks and builds always parse bodies.
    if g_link_allow_gmeta != 0 && mid > 0 {
        let mpath = gmeta_meta_path_ro(canon, src_hash)
        if fs.is_file(mpath) {
            let gtxt = fs.read_text(mpath)
            var dep_keys = StrVec.with_capacity(8)
            if gmeta_validate_header(gtxt, canon, src_hash, dep_keys) {
                var all_deps_ok = true
                var di: i64 = 0
                while di < dep_keys.len() {
                    let dmid = ensure_module_loaded(dep_keys.get(di), entry_dir)
                    if dmid < 0 { all_deps_ok = false; break }
                    di += 1
                }
                if all_deps_ok && g_link_has_cycle == 0 && gmeta_dep_abis_match(gtxt) {
                    let stub_mod = gmeta_hydrate_module(mid, gtxt)
                    g_mod_root[mid] = stub_mod
                    link_set_visiting(mid, 2)
                    return mid
                }
            }
        }
    }

    // Cache miss (or full parse requested): lex, parse, expand include_str, and load deps
    let base = g_link_span_cursor
    g_link_span_cursor += str.len(src) + 16
    ast_register_source(base, base + str.len(src), fpath, src)
    let saved_mod = g_cur_parse_mod
    g_cur_parse_mod = mid
    let sub_st = g_n_kind.len()
    var fdir: str = ""
    if !is_std { fdir = fs.path_parent(fpath) }
    let sub = parse_file_into_ast(src, fdir, base)
    if !is_std { expand_include_strs_range(sub_st, g_n_kind.len(), fdir) }
    g_cur_parse_mod = saved_mod
    g_mod_root[mid] = sub
    var dep_dir: str = entry_dir
    if !is_std && str.len(fdir) > 0 { dep_dir = fdir }
    load_module_deps(mid, dep_dir)
    link_set_visiting(mid, 2)
    mid
}

fn load_module_deps(mid: i64, entry_dir: str) with fs.Read {
    let mod_node: i64 = g_mod_root[mid]
    if mod_node < 0 { return }
    let n = ast_clen(mod_node)
    var i: i64 = 0
    while i < n {
        let it = ast_child(mod_node, i)
        if g_n_kind[it] == NK_USE {
            let uk: i64 = g_n_i0[it]
            let upath = ast_str0(it)
            if uk == USE_AUTO {
                let tmod = ensure_module_loaded(upath, entry_dir)
                if tmod >= 0 {
                    // Resolved as a module import (`use std.fs` or `use app.routes as r`)
                    g_n_i0[it] = USE_MODULE
                    g_n_i1[it] = tmod
                    link_append_dep(mid, g_mod_key.get(tmod))
                } else {
                    // Try stripping final segment as a symbol import (`use std.fs.read_text`)
                    let parent_mod = path_strip_last_segment(upath)
                    let sym = path_last_segment(upath)
                    let pmod = ensure_module_loaded(parent_mod, entry_dir)
                    if pmod >= 0 {
                        let al = ast_str1(it)
                        g_n_i0[it] = USE_SYMBOL
                        g_n_i1[it] = pmod
                        ast_set_sym0(it, sym_intern_str(parent_mod))
                        if str.len(al) > 0 {
                            ast_set_sym1(it, sym_intern_str(str.concat(sym, str.concat("=", al))))
                        } else {
                            ast_set_sym1(it, sym_intern_str(sym))
                        }
                        link_append_dep(mid, g_mod_key.get(pmod))
                    } else {
                        g_n_i1[it] = -1
                        diag_error(
                            "module_not_found",
                            str.concat("cannot find module `", str.concat(upath, "`")),
                            g_n_start[it], g_n_end[it],
                            "check the module path or file name"
                        )
                    }
                }
            } else {
                let tmod = ensure_module_loaded(upath, entry_dir)
                g_n_i1[it] = tmod
                if tmod >= 0 {
                    link_append_dep(mid, g_mod_key.get(tmod))
                } else {
                    diag_error(
                        "module_not_found",
                        str.concat("cannot find module `", str.concat(upath, "`")),
                        g_n_start[it], g_n_end[it],
                        "check the module path or file name"
                    )
                }
            }
        }
        i += 1
    }
}

fn register_module_defs(mid: i64) {
    let mod_node: i64 = g_mod_root[mid]
    if mod_node < 0 { return }
    let n = ast_clen(mod_node)
    var i: i64 = 0
    while i < n {
        let it = ast_child(mod_node, i)
        let dsym = item_def_sym(it)
        if dsym > 0 {
            mod_register_def_sym(mid, dsym, it, mod_item_is_pub(it))
        }
        if g_n_kind[it] == NK_EXTERN {
            var fi = 0
            while fi < ast_clen(it) {
                let f = ast_child(it, fi)
                mod_register_def_sym(mid, g_n_sym0[f], f, mod_item_is_pub(f))
                fi += 1
            }
        }
        if g_n_kind[it] == NK_ENUM {
            let nv = ast_clen(it)
            var vi: i64 = 0
            while vi < nv {
                let v = ast_child(it, vi)
                mod_register_var_sym(mid, g_n_sym0[v], it)
                vi += 1
            }
        }
        i += 1
    }
}

fn bind_module_imports(mid: i64) {
    let mod_node: i64 = g_mod_root[mid]
    if mod_node < 0 { return }
    let n = ast_clen(mod_node)
    var i: i64 = 0
    while i < n {
        let it = ast_child(mod_node, i)
        if g_n_kind[it] == NK_USE {
            let uk: i64 = g_n_i0[it]
            let tmod: i64 = g_n_i1[it]
            if tmod < 0 { i += 1; continue }
            if uk == USE_MODULE {
                var al_sym: i64 = g_n_sym1[it]
                if al_sym <= 0 { al_sym = sym_intern_str(path_last_segment(ast_str0(it))) }
                mod_add_alias_sym(mid, al_sym, tmod)
            } else if uk == USE_SYMBOL {
                let spec_sym: i64 = g_n_sym1[it]
                let spec = sym_str(spec_sym)
                let eq = str.find(spec, "=")
                var orig_sym = spec_sym
                var local_sym = spec_sym
                if eq >= 0 {
                    orig_sym = sym_intern_str(str.slice(spec, 0, eq))
                    local_sym = sym_intern_str(str.slice(spec, eq + 1, str.len(spec)))
                }
                let target_node = mod_resolve_member_sym(tmod, orig_sym)
                if target_node < 0 {
                    diag_error(
                        "unknown_module_item",
                        str.concat("module `", str.concat(g_mod_key.get(tmod), str.concat("` has no item `", str.concat(sym_str(orig_sym), "`")))),
                        g_n_start[it], g_n_end[it],
                        ""
                    )
                } else if tmod != mid && g_res_pub == 0 {
                    diag_error(
                        "private_item",
                        str.concat("item `", str.concat(sym_str(orig_sym), str.concat("` in module `", str.concat(g_mod_key.get(tmod), "` is private")))),
                        g_n_start[it], g_n_end[it],
                        "mark the item `pub` to import it"
                    )
                } else {
                    mod_add_sym_import_sym(mid, local_sym, tmod, orig_sym)
                    if g_n_kind[target_node] == NK_ENUM {
                        let nv = ast_clen(target_node)
                        var vi: i64 = 0
                        while vi < nv {
                            let v = ast_child(target_node, vi)
                            mod_register_var_sym(mid, g_n_sym0[v], target_node)
                            vi += 1
                        }
                    }
                }
            } else if uk == USE_GLOB {
                let troot: i64 = g_mod_root[tmod]
                if troot >= 0 {
                    let tn = ast_clen(troot)
                    var j: i64 = 0
                    while j < tn {
                        let tit = ast_child(troot, j)
                        let dsym = item_def_sym(tit)
                        if dsym > 0 && (tmod == mid || mod_item_is_pub(tit) != 0) {
                            mod_add_sym_import_sym(mid, dsym, tmod, dsym)
                            if g_n_kind[tit] == NK_ENUM {
                                let nv = ast_clen(tit)
                                var vi: i64 = 0
                                while vi < nv {
                                    let v = ast_child(tit, vi)
                                    mod_register_var_sym(mid, g_n_sym0[v], tit)
                                    vi += 1
                                }
                            }
                        }
                        j += 1
                    }
                }
            }
        }
        i += 1
    }
}

/// Internal program parser/linker supporting optional zero-parse `.gmeta` hydration.
pub fn parse_program_opts(entry_path: str, entry_src: str, allow_gmeta: bool, mode_key: str) -> i64 with fs.Read {
    parse_program_for_target(entry_path, entry_src, allow_gmeta, mode_key, native_host())
}

fn p_cli_wants_eager_ast() -> bool {
    let n = sys.argc()
    var i: i64 = 1
    while i < n {
        let a = sys.arg(i)
        if str.eq(a, "--supercompile") || str.eq(a, "--pe") { return true }
        i += 1
    }
    false
}

pub fn parse_program_for_target(entry_path: str, entry_src: str, allow_gmeta: bool, mode_key: str, target: i64) -> i64 with fs.Read {
    g_p_has_view = 0
    g_p_has_server = 0
    g_p_has_user_effects = 0
    g_p_has_memfs = 0
    g_p_in_handler = 0
    ast_init()
    if !allow_gmeta && (str.eq(mode_key, "mir") || str.starts_with(mode_key, "check-")) && !p_cli_wants_eager_ast() {
        ast_begin_lazy()
    }
    g_link_platform = target
    link_reset_visiting()
    // A stub may omit diagnostics and has no executable body. Never opt in
    // implicitly for a target-specific check or a code generation mode.
    g_link_allow_gmeta = if allow_gmeta && mode_key == "check" && !sys.has_env("GRACE_NO_CACHE") { 1 } else { 0 }
    g_link_has_cycle = 0
    let entry_dir = fs.path_parent(entry_path)
    g_link_span_cursor = str.len(entry_src) + 16

    // Module 0 is always the entry file
    let root_mid = mod_register_module("main")
    mod_set_fpath(root_mid, entry_path)
    g_mod_src_hash.set(root_mid, crypto.sha256_str(entry_src))
    link_set_visiting(root_mid, 1)
    ast_register_source(0, str.len(entry_src), entry_path, entry_src)
    g_cur_parse_mod = root_mid
    let root_st = g_n_kind.len()
    let root = parse_file_into_ast(entry_src, entry_dir, 0)
    expand_include_strs_range(root_st, g_n_kind.len(), entry_dir)
    g_mod_root[root_mid] = root

    // Pass 1: Recursively load every reachable module.
    load_module_deps(root_mid, entry_dir)
    link_set_visiting(root_mid, 2)

    if g_ast_has_derive_json != 0 {
        let _ = ensure_module_loaded("std.json", entry_dir)
    }
    if g_mod_by_key.contains("std.memfs") {
        g_p_has_user_effects = 1
        g_p_has_memfs = 1
    }
    if g_p_has_user_effects != 0 {
        let _ = ensure_module_loaded("std.effects_rt", entry_dir)
    }
    if g_p_has_memfs != 0 {
        let _ = ensure_module_loaded("std.memfs", entry_dir)
    }

    // The native backend needs executable bodies, including the implementations of
    // compiler-generated calls. Loading them here keeps their names out of the
    // entry module's imports and subjects them to the normal resolver and checker.
    if str.eq(mode_key, "mir") {
        let _ = ensure_module_loaded("std.rt_core", entry_dir)
        if g_mod_by_key.contains("std.ui") && !target_windows(target) {
            let _ = ensure_module_loaded("std.rt_ui_core", entry_dir)
            let _ = ensure_module_loaded("std.rt_ui_reactive", entry_dir)
            let _ = ensure_module_loaded("std.rt_ui_router", entry_dir)
            let _ = ensure_module_loaded("std.rt_ui_ssr", entry_dir)
            let _ = ensure_module_loaded("std.rt_ui_rpc", entry_dir)
            let _ = ensure_module_loaded("std.rt_ui_platform", entry_dir)
        } else if g_p_has_server != 0 {
            let _ = ensure_module_loaded("std.rt_ui_rpc", entry_dir)
        }
        if target != NATIVE_WEB && (g_mod_by_key.contains("std.net") || g_mod_by_key.contains("std.http")) {
            let _ = ensure_module_loaded("std.rt_net_http", entry_dir)
        }
        if g_mod_by_key.contains("std.crypto") {
            let _ = ensure_module_loaded("std.rt_entropy", entry_dir)
            let _ = ensure_module_loaded("std.crypto_pure", entry_dir)
        }
        if g_mod_by_key.contains("std.json") { let _ = ensure_module_loaded("std.json_pure", entry_dir) }
        if g_mod_by_key.contains("std.regex") { let _ = ensure_module_loaded("std.regex_pure", entry_dir) }
        if g_mod_by_key.contains("std.cli") { let _ = ensure_module_loaded("std.cli_pure", entry_dir) }
        // html and ui literals lower directly even without an explicit import.
        if g_p_has_view != 0 || g_mod_by_key.contains("std.web") {
            let _ = ensure_module_loaded("std.web_pure", entry_dir)
        }
        if g_mod_by_key.contains("std.sys") || g_mod_by_key.contains("std.fs") ||
           g_mod_by_key.contains("std.time") || g_mod_by_key.contains("std.sqlite") {
            let _ = ensure_module_loaded("std.rt_fs_sys_time", entry_dir)
        }
        if g_mod_by_key.contains("std.collections") || g_mod_by_key.contains("std.hash") ||
           g_mod_by_key.contains("std.web_pure") || g_mod_by_key.contains("std.prelude") ||
           g_mod_by_key.contains("std.rt_net_http") || g_mod_by_key.contains("std.rt_ui_core") {
            let _ = ensure_module_loaded("std.rt_swisstable", entry_dir)
        }
    }

    // Pass 2: Register every module's own top-level definitions & pub flags
    var m: i64 = 0
    while m < g_mod_count {
        register_module_defs(m)
        m += 1
    }

    // Pass 3: Bind every module's `use` aliases, selective imports, and glob imports
    // (skipping `.gmeta`-hydrated modules whose bodies aren't checked)
    m = 0
    while m < g_mod_count {
        if g_mod_from_gmeta[m] == 0 {
            bind_module_imports(m)
        }
        m += 1
    }

    // Collect all items across all modules (imported modules first, then entry module)
    var all_items = Vec.with_capacity(256)
    m = 1
    while m < g_mod_count {
        let mroot: i64 = g_mod_root[m]
        if mroot >= 0 {
            let mn = ast_clen(mroot)
            var j: i64 = 0
            while j < mn {
                let it = ast_child(mroot, j)
                if g_n_kind[it] != NK_USE { all_items.push(it) }
                j += 1
            }
        }
        m += 1
    }
    let rn = ast_clen(root)
    var ri: i64 = 0
    while ri < rn {
        let it = ast_child(root, ri)
        if g_n_kind[it] != NK_USE { all_items.push(it) }
        ri += 1
    }

    g_cur_parse_mod = 0
    let unified = ast_new(NK_MODULE, 0, str.len(entry_src), 0, 0, 0, 0, entry_path, "")
    ast_set_children(unified, all_items)
    unified
}

/// Parses a single `.grace` file into its AST without loading imported modules.
/// Used by `grace doc` for fast standalone documentation extraction.
pub fn parse_single_file(file_path: str, src: str) -> i64 {
    g_p_has_user_effects = 0
    g_p_has_memfs = 0
    g_p_in_handler = 0
    ast_init()
    let root_mid = mod_register_module("main")
    g_mod_fpath.set(root_mid, file_path)
    ast_register_source(0, str.len(src), file_path, src)
    g_cur_parse_mod = root_mid
    let root = parse_file_into_ast(src, "", 0)
    g_mod_root[root_mid] = root
    g_cur_parse_mod = 0
    root
}

/// Parses `entry_src` (full AST for monolithic `--emit-ir`, `--target wasm32`, `fmt`, `lint`, `audit`).
pub fn parse_program(entry_path: str, entry_src: str) -> i64 with fs.Read {
    parse_program_opts(entry_path, entry_src, false, "mono")
}

/// Legacy interface reader. Only the bare "check" mode opts into stub hydration.
pub fn parse_program_cached(entry_path: str, entry_src: str, mode_key: str) -> i64 with fs.Read {
    parse_program_opts(entry_path, entry_src, true, mode_key)
}
