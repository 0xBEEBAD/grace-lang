// compiler/lexer.grace — High-Speed UTF-8 Grace Lexer.
//
// Handles nestable `/* */` comments, `//` comments, raw `r#"..."#`, block `"""..."""`,
// interpolated strings (`$ident`, `${expr}`, `$$`), `b"..."`, `c"..."`, tagged strings
// (`re"..."`, `sql"..."`), char/byte literals, hex/bin/oct/dec/float literals, and
// exact `newline_before` tracking for semicolon-free Grace syntax.

use std.str
use compiler.tokens.*

fn is_ident_start(c: i64) -> bool {
    (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c >= 128
}

fn is_ident_cont(c: i64) -> bool {
    is_ident_start(c) || (c >= 48 && c <= 57)
}

fn is_digit(c: i64) -> bool {
    c >= 48 && c <= 57
}

fn hex_val(c: i64) -> i64 {
    if c >= 48 && c <= 57 { return c - 48 }
    if c >= 65 && c <= 70 { return c - 55 }
    if c >= 97 && c <= 102 { return c - 87 }
    -1
}

fn lex_peek(src: str, len: i64, pos: i64) -> i64 {
    if pos >= len { return -1 }
    str.byte_at(src, pos)
}

// Decodes a Grace escape sequence starting right AFTER `\`.
// Returns updated pos via `g_lex_pos` and appends decoded byte(s) into `sb`.
static mut g_lex_pos: i64 = 0
static mut g_lex_has_interp: i64 = 0

fn lex_unescape_into(src: str, len: i64, start_pos: i64, mut sb: StringBuilder) {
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
    else if c == 48 { sb.push_byte(0) }     // \0
    else if c == 36 { sb.push_byte(36) }    // \$
    else if c == 120 {                      // \xNN
        let h1 = hex_val(lex_peek(src, len, p))
        let h2 = hex_val(lex_peek(src, len, p + 1))
        if h1 >= 0 && h2 >= 0 {
            sb.push_byte((h1 << 4) | h2)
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

// Scans a regular `"..."` string starting right AFTER opening `"`.
// If `$ident` or `${...}` appears, sets `g_lex_has_interp = 1` and preserves raw
// body (with `$$` kept for interp parsing); otherwise produces unescaped string.
fn lex_string(src: str, len: i64, start_pos: i64, allow_interp: bool) -> str {
    var p = start_pos
    var has_interp: i64 = 0
    // Fast scan to check if interpolation is present
    if allow_interp {
        var q = start_pos
        while q < len {
            let ch = str.byte_at(src, q)
            if ch == 34 { break } // "
            if ch == 92 { q += 2; continue } // \
            if ch == 36 { // $
                let nxt = lex_peek(src, len, q + 1)
                if nxt == 36 { q += 2; continue } // $$
                if nxt == 123 || is_ident_start(nxt) {
                    has_interp = 1
                    break
                }
            }
            q += 1
        }
    }
    g_lex_has_interp = has_interp

    if has_interp == 1 {
        // Keep raw body so parser can split literal & `$ident` / `${expr}` parts accurately
        var sb = StringBuilder.with_capacity(64)
        var brace_depth: i64 = 0
        while p < len {
            let ch = str.byte_at(src, p)
            if brace_depth == 0 && ch == 34 {
                p += 1
                break
            }
            if ch == 92 && brace_depth == 0 {
                sb.push_byte(92)
                if p + 1 < len {
                    sb.push_byte(str.byte_at(src, p + 1))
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
        let ch = str.byte_at(src, p)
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
fn lex_raw_string(src: str, len: i64, start_pos: i64) -> str {
    var p = start_pos + 1 // skip 'r'
    var hashes: i64 = 0
    while p < len && str.byte_at(src, p) == 35 {
        hashes += 1
        p += 1
    }
    if p < len && str.byte_at(src, p) == 34 { p += 1 }
    let body_start = p
    var body_end = len
    while p < len {
        if str.byte_at(src, p) == 34 {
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
    str.slice(src, body_start, body_end)
}

// Scans triple-quoted block string `"""..."""` starting right AFTER opening `"""`.
fn lex_block_string(src: str, len: i64, start_pos: i64) -> str {
    var p = start_pos
    if lex_peek(src, len, p) == 13 { p += 1 }
    if lex_peek(src, len, p) == 10 { p += 1 }
    let body_start = p
    var body_end = len
    while p + 2 < len {
        if str.byte_at(src, p) == 34 && str.byte_at(src, p + 1) == 34 && str.byte_at(src, p + 2) == 34 {
            body_end = p
            p += 3
            break
        }
        p += 1
    }
    g_lex_pos = p
    str.slice(src, body_start, body_end)
}

pub fn lex_source(src: str) {
    tok_init()
    let len = str.len(src)
    var pos: i64 = 0
    var nl: i64 = 0

    while pos < len {
        let c = str.byte_at(src, pos)

        // Whitespace
        if c == 32 || c == 9 || c == 13 {
            pos += 1
            continue
        }
        if c == 10 {
            nl = 1
            pos += 1
            continue
        }

        // Line comment `// ...`
        if c == 47 && lex_peek(src, len, pos + 1) == 47 {
            pos += 2
            while pos < len && str.byte_at(src, pos) != 10 { pos += 1 }
            continue
        }

        // Nestable block comment `/* ... */`
        if c == 47 && lex_peek(src, len, pos + 1) == 42 {
            pos += 2
            var depth: i64 = 1
            while pos < len && depth > 0 {
                let cc = str.byte_at(src, pos)
                if cc == 10 { nl = 1 }
                if cc == 47 && lex_peek(src, len, pos + 1) == 42 {
                    depth += 1
                    pos += 2
                } else if cc == 42 && lex_peek(src, len, pos + 1) == 47 {
                    depth -= 1
                    pos += 2
                } else {
                    pos += 1
                }
            }
            continue
        }

        let start = pos
        let cur_nl = nl
        nl = 0

        // Triple-quoted string `"""..."""`
        if c == 34 && lex_peek(src, len, pos + 1) == 34 && lex_peek(src, len, pos + 2) == 34 {
            let s = lex_block_string(src, len, pos + 3)
            pos = g_lex_pos
            tok_push(TK_STR, start, pos, cur_nl, 0, s, "")
            continue
        }

        // Regular or interpolated string `"..."`
        if c == 34 {
            let s = lex_string(src, len, pos + 1, true)
            pos = g_lex_pos
            if g_lex_has_interp == 1 {
                tok_push(TK_INTERP, start, pos, cur_nl, 0, s, "")
            } else {
                tok_push(TK_STR, start, pos, cur_nl, 0, s, "")
            }
            continue
        }

        // Char literal `'a'` or `'\n'`
        if c == 39 {
            pos += 1
            var cv: i64 = 0
            if pos < len && str.byte_at(src, pos) == 92 {
                var sb = StringBuilder.with_capacity(8)
                lex_unescape_into(src, len, pos + 1, sb)
                pos = g_lex_pos
                let dec = sb.finish()
                if str.len(dec) > 0 { cv = str.byte_at(dec, 0) }
            } else if pos < len {
                cv = str.byte_at(src, pos)
                pos += 1
            }
            if pos < len && str.byte_at(src, pos) == 39 { pos += 1 }
            tok_push(TK_CHAR, start, pos, cur_nl, cv, "", "")
            continue
        }

        // Numbers: hex 0x, bin 0b, oct 0o, dec int, float
        if is_digit(c) {
            var is_float = false
            var val: i64 = 0
            if c == 48 && (lex_peek(src, len, pos + 1) == 120 || lex_peek(src, len, pos + 1) == 88) {
                pos += 2
                while pos < len {
                    let ch = str.byte_at(src, pos)
                    if ch == 95 { pos += 1; continue }
                    let hv = hex_val(ch)
                    if hv < 0 { break }
                    val = (val << 4) | hv
                    pos += 1
                }
            } else if c == 48 && (lex_peek(src, len, pos + 1) == 98 || lex_peek(src, len, pos + 1) == 66) {
                pos += 2
                while pos < len {
                    let ch = str.byte_at(src, pos)
                    if ch == 95 { pos += 1; continue }
                    if ch != 48 && ch != 49 { break }
                    val = (val << 1) | (ch - 48)
                    pos += 1
                }
            } else if c == 48 && (lex_peek(src, len, pos + 1) == 111 || lex_peek(src, len, pos + 1) == 79) {
                pos += 2
                while pos < len {
                    let ch = str.byte_at(src, pos)
                    if ch == 95 { pos += 1; continue }
                    if ch < 48 || ch > 55 { break }
                    val = (val << 3) | (ch - 48)
                    pos += 1
                }
            } else {
                while pos < len {
                    let ch = str.byte_at(src, pos)
                    if ch == 95 { pos += 1; continue }
                    if !is_digit(ch) { break }
                    val = val * 10 + (ch - 48)
                    pos += 1
                }
                if lex_peek(src, len, pos) == 46 && is_digit(lex_peek(src, len, pos + 1)) {
                    is_float = true
                    pos += 1
                    while pos < len && (is_digit(str.byte_at(src, pos)) || str.byte_at(src, pos) == 95) {
                        pos += 1
                    }
                }
                if lex_peek(src, len, pos) == 101 || lex_peek(src, len, pos) == 69 {
                    let nxt = lex_peek(src, len, pos + 1)
                    if is_digit(nxt) || nxt == 43 || nxt == 45 {
                        is_float = true
                        pos += 1
                        if nxt == 43 || nxt == 45 { pos += 1 }
                        while pos < len && is_digit(str.byte_at(src, pos)) { pos += 1 }
                    }
                }
            }
            let num_end = pos
            // Optional numeric suffix (`i64`, `u64`, `f64`, `u32`, `u8`, `usize`, etc.)
            var suffix: str = ""
            if pos < len && is_ident_start(str.byte_at(src, pos)) {
                let sf_st = pos
                while pos < len && is_ident_cont(str.byte_at(src, pos)) { pos += 1 }
                suffix = str.slice(src, sf_st, pos)
            }
            let raw = str.slice(src, start, num_end)
            if is_float || str.eq(suffix, "f32") || str.eq(suffix, "f64") {
                tok_push(TK_FLOAT, start, pos, cur_nl, str.parse_f64_bits(raw), raw, suffix)
            } else {
                tok_push(TK_INT, start, pos, cur_nl, val, raw, suffix)
            }
            continue
        }

        // Raw string `r#"..."#` or `r"..."`
        if c == 114 {
            let n1 = lex_peek(src, len, pos + 1)
            if n1 == 34 || n1 == 35 {
                var check_p = pos + 1
                while check_p < len && str.byte_at(src, check_p) == 35 { check_p += 1 }
                if lex_peek(src, len, check_p) == 34 {
                    let s = lex_raw_string(src, len, pos)
                    pos = g_lex_pos
                    tok_push(TK_STR, start, pos, cur_nl, 0, s, "")
                    continue
                }
            }
        }

        // Byte literal `b'x'` or byte string `b"..."`
        if c == 98 {
            let n1 = lex_peek(src, len, pos + 1)
            if n1 == 34 {
                let s = lex_string(src, len, pos + 2, false)
                pos = g_lex_pos
                tok_push(TK_BSTR, start, pos, cur_nl, 0, s, "")
                continue
            }
            if n1 == 39 {
                pos += 2
                var bv: i64 = 0
                if pos < len && str.byte_at(src, pos) == 92 {
                    var sb = StringBuilder.with_capacity(8)
                    lex_unescape_into(src, len, pos + 1, sb)
                    pos = g_lex_pos
                    let dec = sb.finish()
                    if str.len(dec) > 0 { bv = str.byte_at(dec, 0) }
                } else if pos < len {
                    bv = str.byte_at(src, pos)
                    pos += 1
                }
                if pos < len && str.byte_at(src, pos) == 39 { pos += 1 }
                tok_push(TK_BYTE, start, pos, cur_nl, bv, "", "")
                continue
            }
        }

        // C-string `c"..."`
        if c == 99 && lex_peek(src, len, pos + 1) == 34 {
            let s = lex_string(src, len, pos + 2, false)
            pos = g_lex_pos
            tok_push(TK_CSTR, start, pos, cur_nl, 0, s, "")
            continue
        }

        // Identifiers, keywords, and tagged strings (`re"..."`, `sql"..."`)
        if is_ident_start(c) {
            pos += 1
            while pos < len && is_ident_cont(str.byte_at(src, pos)) { pos += 1 }
            let word = str.slice(src, start, pos)
            // Tagged string literal e.g. `re"..."` or `sql"..."`
            if lex_peek(src, len, pos) == 34 && (str.eq(word, "re") || str.eq(word, "sql")) {
                let s = lex_string(src, len, pos + 1, true)
                pos = g_lex_pos
                tok_push(TK_TAGSTR, start, pos, cur_nl, g_lex_has_interp, s, word)
                continue
            }
            let kw = tok_keyword_or_ident(word)
            tok_push(kw, start, pos, cur_nl, 0, word, "")
            continue
        }

        // Punctuation & multi-character operators
        pos += 1
        let n1 = lex_peek(src, len, pos)
        var kind = TK_EOF
        if c == 40 { kind = TK_LPAREN }
        else if c == 41 { kind = TK_RPAREN }
        else if c == 91 { kind = TK_LBRACKET }
        else if c == 93 { kind = TK_RBRACKET }
        else if c == 123 { kind = TK_LBRACE }
        else if c == 125 { kind = TK_RBRACE }
        else if c == 44 { kind = TK_COMMA }
        else if c == 58 { kind = TK_COLON }
        else if c == 59 { kind = TK_SEMI }
        else if c == 126 { kind = TK_TILDE }
        else if c == 35 { kind = TK_HASH }
        else if c == 64 {
            if n1 == 33 { pos += 1; kind = TK_ATBANG } else { kind = TK_AT }
        } else if c == 46 {
            if n1 == 46 {
                pos += 1
                if lex_peek(src, len, pos) == 61 { pos += 1; kind = TK_DOTDOTEQ }
                else { kind = TK_DOTDOT }
            } else { kind = TK_DOT }
        } else if c == 63 {
            if n1 == 63 { pos += 1; kind = TK_QUESTQUEST } else { kind = TK_QUESTION }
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
        } else if c == 61 {
            if n1 == 61 { pos += 1; kind = TK_EQEQ }
            else if n1 == 62 { pos += 1; kind = TK_FATARROW }
            else { kind = TK_EQ }
        } else if c == 60 {
            if n1 == 61 { pos += 1; kind = TK_LTEQ }
            else if n1 == 60 {
                pos += 1
                if lex_peek(src, len, pos) == 61 { pos += 1; kind = TK_SHLEQ }
                else { kind = TK_SHL }
            } else { kind = TK_LT }
        } else if c == 62 {
            if n1 == 61 { pos += 1; kind = TK_GTEQ }
            else if n1 == 62 {
                pos += 1
                if lex_peek(src, len, pos) == 61 { pos += 1; kind = TK_SHREQ }
                else { kind = TK_SHR }
            } else { kind = TK_GT }
        }

        if kind != TK_EOF {
            tok_push(kind, start, pos, cur_nl, 0, "", "")
        }
    }

    tok_push(TK_EOF, len, len, 1, 0, "", "")
}
