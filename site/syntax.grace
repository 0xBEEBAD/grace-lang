// site/syntax.grace — Pure-Grace Syntax Highlighter for `std.ui` Code Blocks

use std.str
use std.ui.{Style}
use std.web.{UiNode}
use theme.*

fn ch_is_alpha(b: i64) -> bool {
    (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 95
}

fn ch_is_digit(b: i64) -> bool {
    b >= 48 && b <= 57
}

fn ch_is_ident(b: i64) -> bool {
    ch_is_alpha(b) || ch_is_digit(b)
}

fn is_grace_kw(s: str) -> bool {
    str.eq(s, "fn") || str.eq(s, "pub") || str.eq(s, "let") || str.eq(s, "var") ||
    str.eq(s, "mut") || str.eq(s, "if") || str.eq(s, "else") || str.eq(s, "while") ||
    str.eq(s, "for") || str.eq(s, "in") || str.eq(s, "return") || str.eq(s, "become") ||
    str.eq(s, "with") || str.eq(s, "struct") || str.eq(s, "impl") || str.eq(s, "use") ||
    str.eq(s, "const") || str.eq(s, "comptime") || str.eq(s, "assert") ||
    str.eq(s, "requires") || str.eq(s, "ensures") || str.eq(s, "true") ||
    str.eq(s, "false") || str.eq(s, "self") || str.eq(s, "ui") || str.eq(s, "html")
}

fn is_grace_ty(s: str) -> bool {
    if str.len(s) == 0 { return false }
    let b0 = str.byte_at(s, 0)
    if b0 >= 65 && b0 <= 90 { return true }
    str.eq(s, "i8") || str.eq(s, "i16") || str.eq(s, "i32") || str.eq(s, "i64") ||
    str.eq(s, "u8") || str.eq(s, "u16") || str.eq(s, "u32") || str.eq(s, "u64") ||
    str.eq(s, "f32") || str.eq(s, "f64") || str.eq(s, "bool") || str.eq(s, "str")
}

fn highlight_code_line(ln: str, fs: f64, lh: f64) -> UiNode {
    var toks = StrVec.with_capacity(24)
    var kinds: Vec[i64] = Vec.with_capacity(24)
    let n = ln.len()
    var i: i64 = 0
    while i < n {
        let b = str.byte_at(ln, i)
        if b == 47 && i + 1 < n && str.byte_at(ln, i + 1) == 47 {
            toks.push(str.slice(ln, i, n))
            kinds.push(6)
            i = n
        } else if (b == 114 && i + 2 < n && str.byte_at(ln, i + 1) == 101 && str.byte_at(ln, i + 2) == 34) {
            let st = i
            i += 3
            while i < n && str.byte_at(ln, i) != 34 {
                if str.byte_at(ln, i) == 92 && i + 1 < n { i += 2 } else { i += 1 }
            }
            if i < n { i += 1 }
            toks.push(str.slice(ln, st, i))
            kinds.push(4)
        } else if (b == 115 && i + 3 < n && str.byte_at(ln, i + 1) == 113 && str.byte_at(ln, i + 2) == 108 && str.byte_at(ln, i + 3) == 34) {
            let st = i
            i += 4
            while i < n && str.byte_at(ln, i) != 34 {
                if str.byte_at(ln, i) == 92 && i + 1 < n { i += 2 } else { i += 1 }
            }
            if i < n { i += 1 }
            toks.push(str.slice(ln, st, i))
            kinds.push(4)
        } else if b == 34 {
            let st = i
            i += 1
            while i < n && str.byte_at(ln, i) != 34 {
                if str.byte_at(ln, i) == 92 && i + 1 < n { i += 2 } else { i += 1 }
            }
            if i < n { i += 1 }
            toks.push(str.slice(ln, st, i))
            kinds.push(4)
        } else if ch_is_digit(b) {
            let st = i
            i += 1
            while i < n && (ch_is_ident(str.byte_at(ln, i)) || (str.byte_at(ln, i) == 46 && i + 1 < n && ch_is_digit(str.byte_at(ln, i + 1)))) {
                i += 1
            }
            toks.push(str.slice(ln, st, i))
            kinds.push(5)
        } else if ch_is_alpha(b) {
            let st = i
            i += 1
            while i < n && ch_is_ident(str.byte_at(ln, i)) { i += 1 }
            let word = str.slice(ln, st, i)
            var k: i64 = 0
            if is_grace_kw(word) { k = 1 }
            else if is_grace_ty(word) { k = 2 }
            else if i < n && str.byte_at(ln, i) == 40 { k = 3 }
            toks.push(word)
            kinds.push(k)
        } else {
            let st = i
            i += 1
            while i < n {
                let nb = str.byte_at(ln, i)
                if ch_is_alpha(nb) || ch_is_digit(nb) || nb == 34 || (nb == 47 && i + 1 < n && str.byte_at(ln, i + 1) == 47) {
                    break
                }
                i += 1
            }
            toks.push(str.slice(ln, st, i))
            kinds.push(0)
        }
    }

    let tn = toks.len()
    let base = Style.new().mono().font_size(fs).line_height(lh).shrink(0)
    ui {
        HStack(gap: 0, style: Style.new().w_full().items("center")) {
            for ti in 0..tn {
                let k = kinds[ti]
                let st = if k == 1 {
                    base.bold().color(c_tok_kw())
                } else if k == 2 {
                    base.semibold().color(c_tok_ty())
                } else if k == 3 {
                    base.semibold().color(c_tok_fn())
                } else if k == 4 {
                    base.color(c_tok_str())
                } else if k == 5 {
                    base.color(c_tok_num())
                } else if k == 6 {
                    base.color(c_tok_cm())
                } else {
                    base.color(c_ink())
                }
                Text(style: st) { { toks.get(ti) } }
            }
        }
    }
}

pub fn grace_code_block(code: str, fs: f64, lh: f64, box_st: Style) -> UiNode {
    let lines = str.lines(code)
    let n = lines.len()
    ui {
        VStack(gap: 0, style: box_st.overflow_x_scroll()) {
            for li in 0..n {
                let ln = lines.get(li)
                if ln.len() == 0 {
                    Box(style: Style.new().h(fs * lh)) {}
                } else {
                    @highlight_code_line(ln, fs, lh)
                }
            }
        }
    }
}
