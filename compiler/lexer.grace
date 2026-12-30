// compiler/lexer.grace — Zero-Allocation UTF-8 Grace Lexer.
//
// Handles nestable `/* */` comments, `//` comments, raw `r#"..."#`, block `"""..."""`,
// interpolated strings (`$ident`, `${expr}`, `$$`), `b"..."`, `c"..."`, tagged strings
// (`re"..."`, `sql"..."`), char/byte literals, hex/bin/oct/dec/float literals, and
// exact `newline_before` tracking for semicolon-free Grace syntax.
//
// Stores interned `SymId`s in `g_tok_sym`/`g_tok_tag_sym` and only allocates strings
// in `g_lex_lits` for decoded string/float literals (zero per-token `StrVec` dups!).

use std.str
use compiler.tokens.*
use compiler.ast.*

// Fast integer token symbol pools (parallel to `g_tok_kind/start/end/nl/int`)
// `g_tok_sym[i]`: >=0 is interned `SymId`; <0 is `-(lit_idx + 1)` into `g_lex_lits`
pub static mut g_tok_sym: Vec     = 0
pub static mut g_tok_tag_sym: Vec = 0
pub static mut g_lex_lits: StrVec = 0
static mut g_lex_inited: i64      = 0
static mut g_kw_syms: Vec         = 0

static mut g_lex_pos: i64        = 0
static mut g_lex_has_interp: i64 = 0
static mut g_lex_has_nul: i64    = 0
pub static mut g_lex_file_has_nul: i64 = 0

pub fn lex_lit_put(s: str) -> i64 {
    if str.len(s) == 0 { return 0 }
    let idx = g_lex_lits.len()
    g_lex_lits.push(s)
    0 - idx - 1
}

pub fn lex_tok_str(idx: i64) -> str {
    let s: i64 = g_tok_sym[idx]
    if s == 0 { return "" }
    if s > 0 { return sym_str(s) }
    g_lex_lits.get(0 - s - 1)
}

pub fn lex_lit_get(sym_or_lit: i64) -> str {
    if sym_or_lit == 0 { return "" }
    if sym_or_lit > 0 { return sym_str(sym_or_lit) }
    g_lex_lits.get(0 - sym_or_lit - 1)
}

fn lex_init_pools(src_len: i64) {
    tok_init()
    let est = src_len / 4 + 64
    if g_lex_inited == 0 {
        g_tok_sym = Vec.with_capacity(8192)
        g_tok_tag_sym = Vec.with_capacity(8192)
        g_lex_lits = StrVec.with_capacity(512)
        g_kw_syms = Vec.with_capacity(136)
        var i: i64 = 0
        while i < 136 { g_kw_syms.push(0); i += 1 }
        g_kw_syms[TK_AS] = sym_intern_str("as")
        g_kw_syms[TK_BECOME] = sym_intern_str("become")
        g_kw_syms[TK_BREAK] = sym_intern_str("break")
        g_kw_syms[TK_CATCH] = sym_intern_str("catch")
        g_kw_syms[TK_CHECK] = sym_intern_str("check")
        g_kw_syms[TK_COMPTIME] = sym_intern_str("comptime")
        g_kw_syms[TK_CONST] = sym_intern_str("const")
        g_kw_syms[TK_CONTINUE] = sym_intern_str("continue")
        g_kw_syms[TK_COPY] = sym_intern_str("copy")
        g_kw_syms[TK_DEFER] = sym_intern_str("defer")
        g_kw_syms[TK_DYN] = sym_intern_str("dyn")
        g_kw_syms[TK_EFFECT] = sym_intern_str("effect")
        g_kw_syms[TK_ELSE] = sym_intern_str("else")
        g_kw_syms[TK_ENUM] = sym_intern_str("enum")
        g_kw_syms[TK_ERRDEFER] = sym_intern_str("errdefer")
        g_kw_syms[TK_EXTERN] = sym_intern_str("extern")
        g_kw_syms[TK_FALSE] = sym_intern_str("false")
        g_kw_syms[TK_FN] = sym_intern_str("fn")
        g_kw_syms[TK_FOR] = sym_intern_str("for")
        g_kw_syms[TK_HANDLE] = sym_intern_str("handle")
        g_kw_syms[TK_HANDLER] = sym_intern_str("handler")
        g_kw_syms[TK_IF] = sym_intern_str("if")
        g_kw_syms[TK_IMPL] = sym_intern_str("impl")
        g_kw_syms[TK_IN] = sym_intern_str("in")
        g_kw_syms[TK_IS] = sym_intern_str("is")
        g_kw_syms[TK_LET] = sym_intern_str("let")
        g_kw_syms[TK_LOOP] = sym_intern_str("loop")
        g_kw_syms[TK_MATCH] = sym_intern_str("match")
        g_kw_syms[TK_MUT] = sym_intern_str("mut")
        g_kw_syms[TK_MUST] = sym_intern_str("must")
        g_kw_syms[TK_NEVER] = sym_intern_str("never")
        g_kw_syms[TK_PUB] = sym_intern_str("pub")
        g_kw_syms[TK_RETURN] = sym_intern_str("return")
        g_kw_syms[TK_SELF_LOWER] = sym_intern_str("self")
        g_kw_syms[TK_SELF_UPPER] = sym_intern_str("Self")
        g_kw_syms[TK_STRUCT] = sym_intern_str("struct")
        g_kw_syms[TK_TAKE] = sym_intern_str("take")
        g_kw_syms[TK_TEST] = sym_intern_str("test")
        g_kw_syms[TK_THROW] = sym_intern_str("throw")
        g_kw_syms[TK_THROWS] = sym_intern_str("throws")
        g_kw_syms[TK_TRAIT] = sym_intern_str("trait")
        g_kw_syms[TK_TRUE] = sym_intern_str("true")
        g_kw_syms[TK_TRY] = sym_intern_str("try")
        g_kw_syms[TK_TYPE] = sym_intern_str("type")
        g_kw_syms[TK_UNION] = sym_intern_str("union")
        g_kw_syms[TK_USE] = sym_intern_str("use")
        g_kw_syms[TK_VAR] = sym_intern_str("var")
        g_kw_syms[TK_WHERE] = sym_intern_str("where")
        g_kw_syms[TK_WHILE] = sym_intern_str("while")
        g_kw_syms[TK_WITH] = sym_intern_str("with")
        g_lex_inited = 1
    } else {
        g_tok_sym.clear()
        g_tok_tag_sym.clear()
        g_lex_lits.clear()
    }
    if est > 8192 {
        g_tok_kind.reserve(est)
        g_tok_start.reserve(est)
        g_tok_end.reserve(est)
        g_tok_nl.reserve(est)
        g_tok_int.reserve(est)
        g_tok_sym.reserve(est)
        g_tok_tag_sym.reserve(est)
    }
}

pub fn lex_push(kind: i64, start: i64, end_pos: i64, nl: i64, iv: i64, sym: i64, tsym: i64) {
    g_tok_kind.push(kind)
    g_tok_start.push(start)
    g_tok_end.push(end_pos)
    g_tok_nl.push(nl)
    g_tok_int.push(iv)
    g_tok_sym.push(sym)
    g_tok_tag_sym.push(tsym)
}

@inline
fn is_ident_start(c: i64) -> bool {
    (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == 95 || c >= 128
}

@inline
fn is_ident_cont(c: i64) -> bool {
    (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95 || (c >= 65 && c <= 90) || c >= 128
}

@inline
fn is_digit(c: i64) -> bool {
    c >= 48 && c <= 57
}

@inline
fn hex_val(c: i64) -> i64 {
    if c >= 48 && c <= 57 { return c - 48 }
    if c >= 65 && c <= 70 { return c - 55 }
    if c >= 97 && c <= 102 { return c - 87 }
    -1
}

@inline
fn lex_peek(src: Bytes, len: i64, pos: i64) -> i64 {
    if pos >= len { return -1 }
    src[pos]
}

// Zero-allocation keyword matcher directly on `src[st .. st + n]`.
fn lex_match_kw(src: Bytes, st: i64, n: i64) -> i64 {
    if n < 2 || n > 8 { return TK_IDENT }
    let c0 = src[st]
    if n == 2 {
        let c1 = src[st + 1]
        if c0 == 105 { // i
            if c1 == 102 { return TK_IF }      // if
            if c1 == 110 { return TK_IN }      // in
            if c1 == 115 { return TK_IS }      // is
            return TK_IDENT
        }
        if c0 == 102 && c1 == 110 { return TK_FN } // fn
        if c0 == 97 && c1 == 115 { return TK_AS }  // as
        return TK_IDENT
    }
    if n == 3 {
        let c1 = src[st + 1]
        let c2 = src[st + 2]
        if c0 == 108 && c1 == 101 && c2 == 116 { return TK_LET } // let
        if c0 == 118 && c1 == 97 && c2 == 114 { return TK_VAR }  // var
        if c0 == 112 && c1 == 117 && c2 == 98 { return TK_PUB }  // pub
        if c0 == 109 && c1 == 117 && c2 == 116 { return TK_MUT } // mut
        if c0 == 102 && c1 == 111 && c2 == 114 { return TK_FOR } // for
        if c0 == 117 && c1 == 115 && c2 == 101 { return TK_USE } // use
        if c0 == 116 && c1 == 114 && c2 == 121 { return TK_TRY } // try
        if c0 == 100 && c1 == 121 && c2 == 110 { return TK_DYN } // dyn
        return TK_IDENT
    }
    if n == 4 {
        if c0 == 101 {
            if src.slice_eq_str(st, 4, "else") { return TK_ELSE }
            if src.slice_eq_str(st, 4, "enum") { return TK_ENUM }
        } else if c0 == 116 {
            if src.slice_eq_str(st, 4, "true") { return TK_TRUE }
            if src.slice_eq_str(st, 4, "type") { return TK_TYPE }
            if src.slice_eq_str(st, 4, "take") { return TK_TAKE }
            if src.slice_eq_str(st, 4, "test") { return TK_TEST }
        } else if c0 == 115 {
            if src.slice_eq_str(st, 4, "self") { return TK_SELF_LOWER }
        } else if c0 == 83 {
            if src.slice_eq_str(st, 4, "Self") { return TK_SELF_UPPER }
        } else if c0 == 119 {
            if src.slice_eq_str(st, 4, "with") { return TK_WITH }
        } else if c0 == 105 {
            if src.slice_eq_str(st, 4, "impl") { return TK_IMPL }
        } else if c0 == 108 {
            if src.slice_eq_str(st, 4, "loop") { return TK_LOOP }
        } else if c0 == 109 {
            if src.slice_eq_str(st, 4, "must") { return TK_MUST }
        } else if c0 == 99 {
            if src.slice_eq_str(st, 4, "copy") { return TK_COPY }
        }
        return TK_IDENT
    }
    if n == 5 {
        if c0 == 119 {
            if src.slice_eq_str(st, 5, "while") { return TK_WHILE }
            if src.slice_eq_str(st, 5, "where") { return TK_WHERE }
        } else if c0 == 102 {
            if src.slice_eq_str(st, 5, "false") { return TK_FALSE }
        } else if c0 == 99 {
            if src.slice_eq_str(st, 5, "const") { return TK_CONST }
            if src.slice_eq_str(st, 5, "check") { return TK_CHECK }
            if src.slice_eq_str(st, 5, "catch") { return TK_CATCH }
        } else if c0 == 98 {
            if src.slice_eq_str(st, 5, "break") { return TK_BREAK }
        } else if c0 == 109 {
            if src.slice_eq_str(st, 5, "match") { return TK_MATCH }
        } else if c0 == 100 {
            if src.slice_eq_str(st, 5, "defer") { return TK_DEFER }
        } else if c0 == 116 {
            if src.slice_eq_str(st, 5, "throw") { return TK_THROW }
            if src.slice_eq_str(st, 5, "trait") { return TK_TRAIT }
        } else if c0 == 110 {
            if src.slice_eq_str(st, 5, "never") { return TK_NEVER }
        } else if c0 == 117 {
            if src.slice_eq_str(st, 5, "union") { return TK_UNION }
        }
        return TK_IDENT
    }
    if n == 6 {
        if c0 == 114 {
            if src.slice_eq_str(st, 6, "return") { return TK_RETURN }
        } else if c0 == 115 {
            if src.slice_eq_str(st, 6, "struct") { return TK_STRUCT }
        } else if c0 == 116 {
            if src.slice_eq_str(st, 6, "throws") { return TK_THROWS }
        } else if c0 == 101 {
            if src.slice_eq_str(st, 6, "extern") { return TK_EXTERN }
            if src.slice_eq_str(st, 6, "effect") { return TK_EFFECT }
        } else if c0 == 98 {
            if src.slice_eq_str(st, 6, "become") { return TK_BECOME }
        } else if c0 == 104 {
            if src.slice_eq_str(st, 6, "handle") { return TK_HANDLE }
        }
        return TK_IDENT
    }
    if n == 7 {
        if c0 == 104 && src.slice_eq_str(st, 7, "handler") { return TK_HANDLER }
        return TK_IDENT
    }
    // n == 8
    if c0 == 99 {
        if src.slice_eq_str(st, 8, "continue") { return TK_CONTINUE }
        if src.slice_eq_str(st, 8, "comptime") { return TK_COMPTIME }
    } else if c0 == 101 {
        if src.slice_eq_str(st, 8, "errdefer") { return TK_ERRDEFER }
    }
    TK_IDENT
}

// Decodes a Grace escape sequence starting right AFTER `\`.
// Returns updated pos via `g_lex_pos` and appends decoded byte(s) into `sb`.
fn lex_unescape_into(src: Bytes, len: i64, start_pos: i64, mut sb: StringBuilder) {
    var p = start_pos
    let c = lex_peek(src, len, p)
    if c < 0 {
        g_lex_pos = p
        return
    }
    p += 1
    if c == 110 { sb.push_byte(10) }        // \n
    else if c == 114 { sb.push_byte(13) }   // \r
    else if c == 116 { sb.push_byte(9) }    // \t
    else if c == 92 { sb.push_byte(92) }    // \\
    else if c == 34 { sb.push_byte(34) }    // \"
    else if c == 39 { sb.push_byte(39) }    // \'
    else if c == 48 { g_lex_has_nul = 1; sb.push_byte(0) } // \0
    else if c == 36 { sb.push_byte(36) }    // \$
    else if c == 120 {                      // \xNN
        let h1 = hex_val(lex_peek(src, len, p))
        let h2 = hex_val(lex_peek(src, len, p + 1))
        if h1 >= 0 && h2 >= 0 {
            let bv = (h1 << 4) | h2
            if bv == 0 { g_lex_has_nul = 1 }
            sb.push_byte(bv)
            p += 2
        }
    } else if c == 117 && lex_peek(src, len, p) == 123 { // \u{...}
        p += 1
        var cp: i64 = 0
        while p < len && lex_peek(src, len, p) != 125 {
            let hv = hex_val(lex_peek(src, len, p))
            if hv >= 0 { cp = (cp << 4) | hv }
            p += 1
        }
        if p < len && lex_peek(src, len, p) == 125 { p += 1 }
        if cp == 0 { g_lex_has_nul = 1 }
        if cp < 128 {
            sb.push_byte(cp)
        } else if cp < 2048 {
            sb.push_byte(192 | (cp >> 6))
            sb.push_byte(128 | (cp & 63))
        } else if cp < 65536 {
            sb.push_byte(224 | (cp >> 12))
            sb.push_byte(128 | ((cp >> 6) & 63))
            sb.push_byte(128 | (cp & 63))
        } else {
            sb.push_byte(240 | (cp >> 18))
            sb.push_byte(128 | ((cp >> 12) & 63))
            sb.push_byte(128 | ((cp >> 6) & 63))
            sb.push_byte(128 | (cp & 63))
        }
    } else {
        sb.push_byte(c)
    }
    g_lex_pos = p
}

// Fast-path string scanner: avoids StringBuilder entirely for plain unescaped strings!
fn lex_string(src: Bytes, len: i64, start_pos: i64, allow_interp: bool) -> str {
    g_lex_has_nul = 0
    var p = start_pos
    var has_interp: i64 = 0
    var needs_decode: i64 = 0
    var q = start_pos
    while q < len {
        let ch = src[q]
        if ch == 34 { break } // "
        if ch == 0 { g_lex_has_nul = 1 }
        if ch == 92 { // \
            needs_decode = 1
            q += 2
            continue
        }
        if allow_interp && ch == 36 { // $
            let nxt = lex_peek(src, len, q + 1)
            if nxt == 36 {
                needs_decode = 1
                q += 2
                continue
            }
            if nxt == 123 || is_ident_start(nxt) {
                has_interp = 1
                break
            }
        }
        q += 1
    }
    g_lex_has_interp = has_interp

    // Fast path: plain literal with no escapes, no $$, and no interpolation!
    if has_interp == 0 && needs_decode == 0 {
        let end_q = q
        g_lex_pos = if q < len { q + 1 } else { q }
        if end_q == start_pos { return "" }
        return src.slice_str(start_pos, end_q - start_pos)
    }

    if has_interp == 1 {
        var sb = StringBuilder.with_capacity(64)
        var brace_depth: i64 = 0
        while p < len {
            let ch = src[p]
            if brace_depth == 0 && ch == 34 {
                p += 1
                break
            }
            if ch == 92 && brace_depth == 0 {
                sb.push_byte(92)
                if p + 1 < len {
                    sb.push_byte(src[p + 1])
                    p += 2
                } else {
                    p += 1
                }
                continue
            }
            if ch == 36 && brace_depth == 0 && lex_peek(src, len, p + 1) == 123 {
                sb.push_byte(36)
                sb.push_byte(123)
                brace_depth = 1
                p += 2
                continue
            }
            if brace_depth > 0 {
                if ch == 123 { brace_depth += 1 }
                else if ch == 125 { brace_depth -= 1 }
            }
            sb.push_byte(ch)
            p += 1
        }
        g_lex_pos = p
        return sb.finish()
    }

    var sb = StringBuilder.with_capacity(64)
    while p < len {
        let ch = src[p]
        if ch == 34 { // "
            p += 1
            break
        }
        if ch == 92 { // \
            lex_unescape_into(src, len, p + 1, sb)
            p = g_lex_pos
            continue
        }
        if allow_interp && ch == 36 && lex_peek(src, len, p + 1) == 36 {
            sb.push_byte(36)
            p += 2
            continue
        }
        sb.push_byte(ch)
        p += 1
    }
    g_lex_pos = p
    sb.finish()
}

// Scans raw string `r#"..."#` starting at `r`, returning decoded string.
fn lex_raw_string(src: Bytes, len: i64, start_pos: i64) -> str {
    g_lex_has_nul = 0
    var p = start_pos + 1 // skip 'r'
    var hashes: i64 = 0
    while p < len && src[p] == 35 {
        hashes += 1
        p += 1
    }
    if p < len && src[p] == 34 { p += 1 }
    let body_start = p
    var body_end = len
    while p < len {
        if src[p] == 0 { g_lex_has_nul = 1 }
        if src[p] == 34 {
            var matched = true
            var h: i64 = 0
            while h < hashes {
                if lex_peek(src, len, p + 1 + h) != 35 {
                    matched = false
                    break
                }
                h += 1
            }
            if matched {
                body_end = p
                p = p + 1 + hashes
                break
            }
        }
        p += 1
    }
    g_lex_pos = p
    src.slice_str(body_start, body_end - body_start)
}

// Scans triple-quoted block string `"""..."""` starting right AFTER opening `"""`.
fn lex_block_string(src: Bytes, len: i64, start_pos: i64) -> str {
    g_lex_has_nul = 0
    var p = start_pos
    if lex_peek(src, len, p) == 13 { p += 1 }
    if lex_peek(src, len, p) == 10 { p += 1 }
    let body_start = p
    var body_end = len
    while p + 2 < len {
        if src[p] == 0 { g_lex_has_nul = 1 }
        if src[p] == 34 && src[p + 1] == 34 && src[p + 2] == 34 {
            body_end = p
            p += 3
            break
        }
        p += 1
    }
    g_lex_pos = p
    src.slice_str(body_start, body_end - body_start)
}

pub fn lex_source(source: str) {
    let src = Bytes.from_str(source)
    let len = src.len()
    lex_init_pools(len)
    g_lex_file_has_nul = 0
    var pos: i64 = 0
    var nl: i64 = 0

    while pos < len {
        let c = src[pos]

        // Whitespace (fast-skip space runs)
        if c == 32 {
            pos += 1
            while pos < len && src[pos] == 32 { pos += 1 }
            continue
        }
        if c == 10 {
            nl = 1
            pos += 1
            continue
        }
        if c == 9 || c == 13 {
            pos += 1
            continue
        }

        // Comments `// ...` and nestable `/* ... */`
        if c == 47 && pos + 1 < len {
            let nc = src[pos + 1]
            if nc == 47 {
                pos += 2
                while pos < len && src[pos] != 10 { pos += 1 }
                continue
            }
            if nc == 42 {
                pos += 2
                var depth: i64 = 1
                while pos < len && depth > 0 {
                    let cc = src[pos]
                    if cc == 10 { nl = 1 }
                    if cc == 47 && pos + 1 < len && src[pos + 1] == 42 {
                        depth += 1
                        pos += 2
                    } else if cc == 42 && pos + 1 < len && src[pos + 1] == 47 {
                        depth -= 1
                        pos += 2
                    } else {
                        pos += 1
                    }
                }
                continue
            }
        }

        let start = pos
        let cur_nl = nl
        nl = 0

        // Identifiers, keywords, raw/byte/c/tagged strings
        if is_ident_start(c) {
            // Raw string `r#"..."#` or `r"..."`
            if c == 114 && pos + 1 < len {
                let n1 = src[pos + 1]
                if n1 == 34 || n1 == 35 {
                    var check_p = pos + 1
                    while check_p < len && src[check_p] == 35 { check_p += 1 }
                    if check_p < len && src[check_p] == 34 {
                        let s = lex_raw_string(src, len, pos)
                        pos = g_lex_pos
                        if g_lex_has_nul != 0 { g_lex_file_has_nul = 1 }
                        lex_push(TK_STR, start, pos, cur_nl, g_lex_has_nul, lex_lit_put(s), 0)
                        continue
                    }
                }
            }
            // Byte literal `b'x'` or byte string `b"..."`
            if c == 98 && pos + 1 < len {
                let n1 = src[pos + 1]
                if n1 == 34 {
                    let s = lex_string(src, len, pos + 2, false)
                    pos = g_lex_pos
                    if g_lex_has_nul != 0 { g_lex_file_has_nul = 1 }
                    lex_push(TK_BSTR, start, pos, cur_nl, g_lex_has_nul, lex_lit_put(s), 0)
                    continue
                }
                if n1 == 39 {
                    pos += 2
                    var bv: i64 = 0
                    if pos < len && src[pos] == 92 {
                        var sb = StringBuilder.with_capacity(8)
                        lex_unescape_into(src, len, pos + 1, sb)
                        pos = g_lex_pos
                        let dec = sb.finish()
                        if str.len(dec) > 0 { bv = str.byte_at(dec, 0) }
                    } else if pos < len {
                        bv = src[pos]
                        pos += 1
                    }
                    if pos < len && src[pos] == 39 { pos += 1 }
                    lex_push(TK_BYTE, start, pos, cur_nl, bv, 0, 0)
                    continue
                }
            }
            // C-string `c"..."`
            if c == 99 && pos + 1 < len && src[pos + 1] == 34 {
                let s = lex_string(src, len, pos + 2, false)
                pos = g_lex_pos
                if g_lex_has_nul != 0 { g_lex_file_has_nul = 1 }
                lex_push(TK_CSTR, start, pos, cur_nl, g_lex_has_nul, lex_lit_put(s), 0)
                continue
            }

            pos += 1
            while pos < len && is_ident_cont(src[pos]) { pos += 1 }
            let wlen = pos - start
            // Tagged string literal e.g. `re"..."` or `sql"..."`
            if pos < len && src[pos] == 34 {
                if (wlen == 2 && c == 114 && src[start + 1] == 101) ||
                   (wlen == 3 && c == 115 && src[start + 1] == 113 && src[start + 2] == 108)
                {
                    let tag_sym = if wlen == 2 { SYM_RE } else { SYM_SQL }
                    let s = lex_string(src, len, pos + 1, true)
                    pos = g_lex_pos
                    lex_push(TK_TAGSTR, start, pos, cur_nl, g_lex_has_interp, lex_lit_put(s), tag_sym)
                    continue
                }
            }
            let kw = lex_match_kw(src, start, wlen)
            if kw != TK_IDENT {
                lex_push(kw, start, pos, cur_nl, 0, g_kw_syms[kw], 0)
            } else {
                let sym = sym_intern_bytes(src, start, wlen)
                lex_push(TK_IDENT, start, pos, cur_nl, 0, sym, 0)
            }
            continue
        }

        // Numbers: hex 0x, bin 0b, oct 0o, dec int, float
        if is_digit(c) {
            var is_float = false
            var val: i64 = 0
            if c == 48 && pos + 1 < len && (src[pos + 1] == 120 || src[pos + 1] == 88) {
                pos += 2
                while pos < len {
                    let ch = src[pos]
                    if ch == 95 { pos += 1; continue }
                    let hv = hex_val(ch)
                    if hv < 0 { break }
                    val = (val << 4) | hv
                    pos += 1
                }
            } else if c == 48 && pos + 1 < len && (src[pos + 1] == 98 || src[pos + 1] == 66) {
                pos += 2
                while pos < len {
                    let ch = src[pos]
                    if ch == 95 { pos += 1; continue }
                    if ch != 48 && ch != 49 { break }
                    val = (val << 1) | (ch - 48)
                    pos += 1
                }
            } else if c == 48 && pos + 1 < len && (src[pos + 1] == 111 || src[pos + 1] == 79) {
                pos += 2
                while pos < len {
                    let ch = src[pos]
                    if ch == 95 { pos += 1; continue }
                    if ch < 48 || ch > 55 { break }
                    val = (val << 3) | (ch - 48)
                    pos += 1
                }
            } else {
                while pos < len {
                    let ch = src[pos]
                    if ch == 95 { pos += 1; continue }
                    if !is_digit(ch) { break }
                    val = val * 10 + (ch - 48)
                    pos += 1
                }
                if pos + 1 < len && src[pos] == 46 && is_digit(src[pos + 1]) {
                    is_float = true
                    pos += 1
                    while pos < len && (is_digit(src[pos]) || src[pos] == 95) {
                        pos += 1
                    }
                }
                if pos < len && (src[pos] == 101 || src[pos] == 69) {
                    let nxt = lex_peek(src, len, pos + 1)
                    if is_digit(nxt) || nxt == 43 || nxt == 45 {
                        is_float = true
                        pos += 1
                        if nxt == 43 || nxt == 45 { pos += 1 }
                        while pos < len && (is_digit(src[pos]) || src[pos] == 95) { pos += 1 }
                    }
                }
            }
            let num_end = pos
            var sf_sym: i64 = 0
            if pos < len && is_ident_start(src[pos]) {
                let sf_st = pos
                while pos < len && is_ident_cont(src[pos]) { pos += 1 }
                sf_sym = sym_intern_bytes(src, sf_st, pos - sf_st)
                if (sym_flags(sf_sym) & SYMF_PRIM_FLOAT) != 0 { is_float = true }
            }
            if is_float {
                let raw = src.slice_str(start, num_end - start)
                let clean = if str.contains(raw, "_") { str.replace_all(raw, "_", "") } else { raw }
                lex_push(TK_FLOAT, start, pos, cur_nl, str.parse_f64_bits(clean), lex_lit_put(raw), sf_sym)
            } else {
                lex_push(TK_INT, start, pos, cur_nl, val, 0, sf_sym)
            }
            continue
        }

        // Triple-quoted string `"""..."""` or regular/interpolated string `"..."`
        if c == 34 {
            if pos + 2 < len && src[pos + 1] == 34 && src[pos + 2] == 34 {
                let s = lex_block_string(src, len, pos + 3)
                pos = g_lex_pos
                if g_lex_has_nul != 0 { g_lex_file_has_nul = 1 }
                lex_push(TK_STR, start, pos, cur_nl, g_lex_has_nul, lex_lit_put(s), 0)
                continue
            }
            let s = lex_string(src, len, pos + 1, true)
            pos = g_lex_pos
            if g_lex_has_interp == 1 {
                lex_push(TK_INTERP, start, pos, cur_nl, 0, lex_lit_put(s), 0)
            } else {
                if g_lex_has_nul != 0 { g_lex_file_has_nul = 1 }
                lex_push(TK_STR, start, pos, cur_nl, g_lex_has_nul, lex_lit_put(s), 0)
            }
            continue
        }

        // Char literal `'a'` or `'\n'`
        if c == 39 {
            pos += 1
            var cv: i64 = 0
            if pos < len && src[pos] == 92 {
                var sb = StringBuilder.with_capacity(8)
                lex_unescape_into(src, len, pos + 1, sb)
                pos = g_lex_pos
                let dec = sb.finish()
                if str.len(dec) > 0 { cv = str.byte_at(dec, 0) }
            } else if pos < len {
                cv = src[pos]
                pos += 1
            }
            if pos < len && src[pos] == 39 { pos += 1 }
            lex_push(TK_CHAR, start, pos, cur_nl, cv, 0, 0)
            continue
        }

        // Punctuation & multi-character operators
        pos += 1
        let n1 = if pos < len { src[pos] } else { -1 }
        var kind = TK_EOF
        if c == 40 { kind = TK_LPAREN }
        else if c == 41 { kind = TK_RPAREN }
        else if c == 44 { kind = TK_COMMA }
        else if c == 46 {
            if n1 == 46 {
                pos += 1
                if pos < len && src[pos] == 61 { pos += 1; kind = TK_DOTDOTEQ }
                else { kind = TK_DOTDOT }
            } else { kind = TK_DOT }
        } else if c == 123 { kind = TK_LBRACE }
        else if c == 125 { kind = TK_RBRACE }
        else if c == 91 { kind = TK_LBRACKET }
        else if c == 93 { kind = TK_RBRACKET }
        else if c == 58 { kind = TK_COLON }
        else if c == 59 { kind = TK_SEMI }
        else if c == 61 {
            if n1 == 61 { pos += 1; kind = TK_EQEQ }
            else if n1 == 62 { pos += 1; kind = TK_FATARROW }
            else { kind = TK_EQ }
        } else if c == 43 {
            if n1 == 61 { pos += 1; kind = TK_PLUSEQ } else { kind = TK_PLUS }
        } else if c == 45 {
            if n1 == 62 { pos += 1; kind = TK_ARROW }
            else if n1 == 61 { pos += 1; kind = TK_MINUSEQ }
            else { kind = TK_MINUS }
        } else if c == 42 {
            if n1 == 61 { pos += 1; kind = TK_STAREQ } else { kind = TK_STAR }
        } else if c == 47 {
            if n1 == 61 { pos += 1; kind = TK_SLASHEQ } else { kind = TK_SLASH }
        } else if c == 37 {
            if n1 == 61 { pos += 1; kind = TK_PERCENTEQ } else { kind = TK_PERCENT }
        } else if c == 38 {
            if n1 == 38 { pos += 1; kind = TK_AMPAMP }
            else if n1 == 61 { pos += 1; kind = TK_AMPEQ }
            else { kind = TK_AMP }
        } else if c == 124 {
            if n1 == 124 { pos += 1; kind = TK_PIPEPIPE }
            else if n1 == 61 { pos += 1; kind = TK_PIPEEQ }
            else { kind = TK_PIPE }
        } else if c == 94 {
            if n1 == 61 { pos += 1; kind = TK_CARETEQ } else { kind = TK_CARET }
        } else if c == 33 {
            if n1 == 61 { pos += 1; kind = TK_BANGEQ } else { kind = TK_BANG }
        } else if c == 60 {
            if n1 == 61 { pos += 1; kind = TK_LTEQ }
            else if n1 == 60 {
                pos += 1
                if pos < len && src[pos] == 61 { pos += 1; kind = TK_SHLEQ }
                else { kind = TK_SHL }
            } else { kind = TK_LT }
        } else if c == 62 {
            if n1 == 61 { pos += 1; kind = TK_GTEQ }
            else if n1 == 62 {
                pos += 1
                if pos < len && src[pos] == 61 { pos += 1; kind = TK_SHREQ }
                else { kind = TK_SHR }
            } else { kind = TK_GT }
        } else if c == 63 {
            if n1 == 63 { pos += 1; kind = TK_QUESTQUEST } else { kind = TK_QUESTION }
        } else if c == 64 {
            if n1 == 33 { pos += 1; kind = TK_ATBANG } else { kind = TK_AT }
        } else if c == 126 { kind = TK_TILDE }
        else if c == 35 { kind = TK_HASH }

        if kind != TK_EOF {
            lex_push(kind, start, pos, cur_nl, 0, 0, 0)
        }
    }

    lex_push(TK_EOF, len, len, 1, 0, 0, 0)
}
