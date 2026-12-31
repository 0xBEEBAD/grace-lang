//! Grace 100% Pure-Grace Linear-Time Regular Expression Engine (`std.regex_pure`).
//!
//! Zero C regex runtime (`__rt.regex_*` / POSIX `regex.h`) — 100% pure Grace:
//! - Guaranteed O(N*M) linear-time Thompson NFA / PikeVM execution (100% immune to
//!   catastrophic backtracking / ReDoS, matching RE2 & Rust `regex` guarantees)
//! - Compact single-word 64-bit bytecode VM (`OP_CHAR`, `OP_ANY`, `OP_CLASS`, `OP_SPLIT`,
//!   `OP_JMP`, `OP_SAVE`, `OP_ASSERT_BOL`, `OP_ASSERT_EOL`, `OP_ASSERT_WORD`,
//!   `OP_ASSERT_NONWORD`, `OP_MATCH`)
//! - Full modern regex syntax:
//!   - Literals, `.` (any non-newline, or any with `(?s)`), `^`, `$`, `\A`, `\z`, `\b`, `\B`
//!   - Greedy (`*`, `+`, `?`, `{m}`, `{m,}`, `{m,n}`) & non-greedy (`*?`, `+?`, `??`, `{m,n}?`)
//!   - Character classes (`[abc]`, `[^abc]`, `[a-z0-9_]`), shorthands (`\d`/`\D`, `\w`/`\W`,
//!     `\s`/`\S`), hex escapes (`\xHH`), POSIX classes (`[:alpha:]`, `[:alnum:]`, `[:digit:]`,
//!     `[:xdigit:]`, `[:space:]`, `[:blank:]`, `[:lower:]`, `[:upper:]`, `[:punct:]`,
//!     `[:print:]`, `[:graph:]`, `[:cntrl:]`, `[:ascii:]`, `[:word:]`)
//!   - Alternation `|`, unlimited capturing groups `(...)`, non-capturing `(?:...)`,
//!     inline & scoped flags `(?i)`, `(?-i)`, `(?m)`, `(?s)`, `(?i:...)`
//! - Compile-time start-anchor detection + SIMD `Bytes.find_byte` literal-prefix acceleration
//! - Rich `RegexMatch` single-pass captures, `$0`/`$1`..`${N}`/`$$` backreference replacement,
//!   `split`, `find_all`, and full RAII cleanup via `__drop`
//!
//! NOTE (staging name): `PureRegex` avoids colliding with the active compiler's legacy
//! `LK_REGEX` hook while staged in `std/regex_pure.grace`. On cutover to `std/regex.grace`,
//! rename `PureRegex` -> `Regex`.

use std.str
use std.bits
use std.hint
use std.rt_common.{rt_memchr, rt_memcmp}
use std.rt_alloc.{grace_alloc, rt_str_cache_put}
use std.rt_str.{rt_sb_push_mem}

// Fast deterministic direct-executor opcodes (zero-alloc, backtracking-free)
const FOP_CHAR: i64      = 1
const FOP_ANY: i64       = 2
const FOP_CLASS: i64     = 3
const FOP_LIT: i64       = 4
const FOP_SAVE: i64      = 5
const FOP_ASSERT: i64    = 6
const FOP_REP_CHAR: i64  = 7
const FOP_REP_CLASS: i64 = 8
const FOP_REP_ANY: i64   = 9
const FOP_ALT_LIT: i64   = 10

// ---------------------------------------------------------------------------
// VM Instruction Opcodes & 64-Bit Packing
// ---------------------------------------------------------------------------
// Layout: bits 56..63 = op (8b), bits 28..55 = arg1 (28b), bits 0..27 = arg2 (28b)

const OP_CHAR: i64           = 1
const OP_ANY: i64            = 2
const OP_CLASS: i64          = 3
const OP_SPLIT: i64          = 4
const OP_JMP: i64            = 5
const OP_SAVE: i64           = 6
const OP_ASSERT_BOL: i64     = 7
const OP_ASSERT_EOL: i64     = 8
const OP_ASSERT_WORD: i64    = 9
const OP_ASSERT_NONWORD: i64 = 10
const OP_MATCH: i64          = 11

const MASK28: i64 = 0x0FFFFFFF
const MASK24: i64 = 0x00FFFFFF

// AST node kinds
const AST_EMPTY: i64  = 0
const AST_CHAR: i64   = 1
const AST_ANY: i64    = 2
const AST_CLASS: i64  = 3
const AST_ASSERT: i64 = 4
const AST_CONCAT: i64 = 5
const AST_ALT: i64    = 6
const AST_QUANT: i64  = 7
const AST_GROUP: i64  = 8

const ATOM_FLAG_ONLY: i64 = -2

// Parser flags
const FLAG_I: i64 = 1 // case-insensitive
const FLAG_M: i64 = 2 // multiline (^/$ match around \n)
const FLAG_S: i64 = 4 // dotall (. matches \n)

// Limits
const MAX_PARSE_DEPTH: i64  = 128
const MAX_REPEAT_BOUND: i64 = 1000
const MAX_PROG_INSTS: i64   = 65536

// Compile error codes (zero heap allocation on error)
const RE_OK: i64                = 0
const RE_UNMATCHED_LPAREN: i64  = 1
const RE_UNMATCHED_RPAREN: i64  = 2
const RE_UNCLOSED_CLASS: i64    = 3
const RE_INVALID_RANGE: i64     = 4
const RE_TRAILING_ESCAPE: i64   = 5
const RE_INVALID_HEX: i64       = 6
const RE_BAD_QUANTIFIER: i64    = 7
const RE_BAD_REPEAT: i64        = 8
const RE_INVALID_GROUP: i64     = 9
const RE_INVALID_POSIX: i64     = 10
const RE_MAX_DEPTH: i64         = 11
const RE_PROG_TOO_LARGE: i64    = 12

// ---------------------------------------------------------------------------
// Inline Instruction & Character Helpers
// ---------------------------------------------------------------------------

@inline
fn pack_inst(op: i64, a1: i64, a2: i64) -> i64 {
    (op << 56) | ((a1 & MASK28) << 28) | (a2 & MASK28)
}

@inline
fn inst_op(w: i64) -> i64 {
    bits.lshr(w, 56)
}

@inline
fn inst_a1(w: i64) -> i64 {
    bits.lshr(w, 28) & MASK28
}

@inline
fn inst_a2(w: i64) -> i64 {
    w & MASK28
}

@inline
fn is_ascii_alpha(b: i64) -> bool {
    (b >= 65 && b <= 90) || (b >= 97 && b <= 122)
}

@inline
fn is_word_byte(b: i64) -> bool {
    (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 95
}

@inline
fn hex_nib(b: i64) -> i64 {
    if b >= 48 && b <= 57 { return b - 48 }
    if b >= 97 && b <= 102 { return b - 87 }
    if b >= 65 && b <= 70 { return b - 55 }
    -1
}

@inline
fn class_test(classes: Vec, cid: i64, b: i64) -> bool {
    let word = classes[(cid << 2) + bits.lshr(b, 6)]
    (bits.lshr(word, b & 63) & 1) != 0
}

@inline
fn inst_matches_byte(w: i64, classes: Vec, b: i64) -> bool {
    let op = inst_op(w)
    if op == OP_CHAR {
        let ch = inst_a1(w)
        if b == ch { return true }
        if inst_a2(w) != 0 {
            return (b | 32) == ch && b >= 65 && b <= 90
        }
        return false
    }
    if op == OP_ANY {
        if inst_a1(w) != 0 { return true }
        return b != 10
    }
    if op == OP_CLASS {
        return class_test(classes, inst_a1(w), b)
    }
    false
}

@inline
fn assert_holds_raw(op: i64, flag: i64, src_ptr: i64, n: i64, sp: i64) -> bool {
    if op == OP_ASSERT_BOL {
        if sp == 0 { return true }
        return flag != 0 && sp > 0 && __mem.load_u8(src_ptr, sp - 1) == 10
    }
    if op == OP_ASSERT_EOL {
        if sp == n { return true }
        return flag != 0 && sp < n && __mem.load_u8(src_ptr, sp) == 10
    }
    if op == OP_ASSERT_WORD {
        let prev_w = sp > 0 && is_word_byte(__mem.load_u8(src_ptr, sp - 1))
        let curr_w = sp < n && is_word_byte(__mem.load_u8(src_ptr, sp))
        return prev_w != curr_w
    }
    if op == OP_ASSERT_NONWORD {
        let prev_w = sp > 0 && is_word_byte(__mem.load_u8(src_ptr, sp - 1))
        let curr_w = sp < n && is_word_byte(__mem.load_u8(src_ptr, sp))
        return prev_w == curr_w
    }
    false
}

@inline
fn bm4_has(bm: Vec, b: i64) -> bool {
    let wi = bits.lshr(b, 6)
    let word = bm[wi]
    (bits.lshr(word, b & 63) & 1) != 0
}

@inline
fn raw_slice_str(src_ptr: i64, off: i64, len: i64) -> str {
    if len <= 0 {
        let e = grace_alloc(1)
        __mem.store_u8(e, 0, 0)
        return __mem.str_from_ptr(e)
    }
    let out = grace_alloc(len + 1)
    __mem.memcpy(out, src_ptr + off, len)
    __mem.store_u8(out, len, 0)
    if len > 32 { rt_str_cache_put(out, len) }
    __mem.str_from_ptr(out)
}

// ---------------------------------------------------------------------------
// 256-Bit Character Class Builder Helpers
// ---------------------------------------------------------------------------

fn bitmap_set_bit(mut bm: Vec, b: i64) {
    let wi = bits.lshr(b, 6)
    bm[wi] = bm[wi] | (1 << (b & 63))
}

fn bitmap_set_range(mut bm: Vec, lo: i64, hi: i64) {
    var c = lo
    while c <= hi {
        let wi = bits.lshr(c, 6)
        bm[wi] = bm[wi] | (1 << (c & 63))
        c += 1
    }
}

fn bitmap_add_shorthand(mut bm: Vec, ch: i64) -> bool {
    if ch == 100 { // \d: 0-9
        bitmap_set_range(mut bm, 48, 57)
        return true
    }
    if ch == 68 { // \D: ^0-9
        bitmap_set_range(mut bm, 0, 47)
        bitmap_set_range(mut bm, 58, 255)
        return true
    }
    if ch == 119 { // \w: 0-9 A-Z _ a-z
        bitmap_set_range(mut bm, 48, 57)
        bitmap_set_range(mut bm, 65, 90)
        bitmap_set_bit(mut bm, 95)
        bitmap_set_range(mut bm, 97, 122)
        return true
    }
    if ch == 87 { // \W
        var c: i64 = 0
        while c < 256 {
            if !is_word_byte(c) { bitmap_set_bit(mut bm, c) }
            c += 1
        }
        return true
    }
    if ch == 115 { // \s: space, \t, \n, \v, \f, \r
        bitmap_set_bit(mut bm, 32)
        bitmap_set_range(mut bm, 9, 13)
        return true
    }
    if ch == 83 { // \S
        var c: i64 = 0
        while c < 256 {
            if c != 32 && (c < 9 || c > 13) { bitmap_set_bit(mut bm, c) }
            c += 1
        }
        return true
    }
    false
}

fn bitmap_add_posix(mut bm: Vec, pat: Bytes, off: i64, nlen: i64) -> bool {
    if pat.slice_eq_str(off, nlen, "digit") {
        bitmap_set_range(mut bm, 48, 57)
        return true
    }
    if pat.slice_eq_str(off, nlen, "alpha") {
        bitmap_set_range(mut bm, 65, 90)
        bitmap_set_range(mut bm, 97, 122)
        return true
    }
    if pat.slice_eq_str(off, nlen, "alnum") {
        bitmap_set_range(mut bm, 48, 57)
        bitmap_set_range(mut bm, 65, 90)
        bitmap_set_range(mut bm, 97, 122)
        return true
    }
    if pat.slice_eq_str(off, nlen, "lower") {
        bitmap_set_range(mut bm, 97, 122)
        return true
    }
    if pat.slice_eq_str(off, nlen, "upper") {
        bitmap_set_range(mut bm, 65, 90)
        return true
    }
    if pat.slice_eq_str(off, nlen, "xdigit") {
        bitmap_set_range(mut bm, 48, 57)
        bitmap_set_range(mut bm, 65, 70)
        bitmap_set_range(mut bm, 97, 102)
        return true
    }
    if pat.slice_eq_str(off, nlen, "space") {
        bitmap_set_bit(mut bm, 32)
        bitmap_set_range(mut bm, 9, 13)
        return true
    }
    if pat.slice_eq_str(off, nlen, "blank") {
        bitmap_set_bit(mut bm, 32)
        bitmap_set_bit(mut bm, 9)
        return true
    }
    if pat.slice_eq_str(off, nlen, "word") {
        bitmap_set_range(mut bm, 48, 57)
        bitmap_set_range(mut bm, 65, 90)
        bitmap_set_bit(mut bm, 95)
        bitmap_set_range(mut bm, 97, 122)
        return true
    }
    if pat.slice_eq_str(off, nlen, "ascii") {
        bitmap_set_range(mut bm, 0, 127)
        return true
    }
    if pat.slice_eq_str(off, nlen, "cntrl") {
        bitmap_set_range(mut bm, 0, 31)
        bitmap_set_bit(mut bm, 127)
        return true
    }
    if pat.slice_eq_str(off, nlen, "print") {
        bitmap_set_range(mut bm, 32, 126)
        return true
    }
    if pat.slice_eq_str(off, nlen, "graph") {
        bitmap_set_range(mut bm, 33, 126)
        return true
    }
    if pat.slice_eq_str(off, nlen, "punct") {
        bitmap_set_range(mut bm, 33, 47)
        bitmap_set_range(mut bm, 58, 64)
        bitmap_set_range(mut bm, 91, 96)
        bitmap_set_range(mut bm, 123, 126)
        return true
    }
    false
}

fn bitmap_case_fold_ascii(mut bm: Vec) {
    // ASCII 'A'..'Z' (65..90) and 'a'..'z' (97..122) all live in word 1 (bits 64..127)
    var c: i64 = 65
    while c <= 90 {
        let up = (bits.lshr(bm[1], c - 64) & 1) != 0
        let lo = (bits.lshr(bm[1], (c + 32) - 64) & 1) != 0
        if up || lo {
            bm[1] = bm[1] | (1 << (c - 64)) | (1 << ((c + 32) - 64))
        }
        c += 1
    }
}

// ---------------------------------------------------------------------------
// Internal Parser & AST -> Bytecode Compiler State
// ---------------------------------------------------------------------------

struct ReParser {
    pat: Bytes,
    pos: i64,
    plen: i64,
    flags: i64,
    depth: i64,
    num_groups: i64,
    err_code: i64,
    err_off: i64,
    ast_kind: Vec,
    ast_a0: Vec,
    ast_a1: Vec,
    ast_ch: Vec,
}

impl ReParser {
    fn __drop(mut self) {
        __rt.bytes_free(self.pat)
        __rt.vec_free(self.ast_kind)
        __rt.vec_free(self.ast_a0)
        __rt.vec_free(self.ast_a1)
        __rt.vec_free(self.ast_ch)
    }
}

fn ast_push(mut p: ReParser, kind: i64, a0: i64, a1: i64) -> i64 {
    var ak = p.ast_kind
    var aa0 = p.ast_a0
    var aa1 = p.ast_a1
    let id = ak.len()
    ak.push(kind)
    aa0.push(a0)
    aa1.push(a1)
    id
}

fn push_class_bitmap(mut classes: Vec, bm: Vec) -> i64 {
    let cid = classes.len() >> 2
    classes.push(bm[0])
    classes.push(bm[1])
    classes.push(bm[2])
    classes.push(bm[3])
    cid
}

fn parse_escape_byte(mut p: ReParser) -> i64 {
    // Assumes `p.pos` points to character right AFTER `\`
    if p.pos >= p.plen {
        p.err_code = RE_TRAILING_ESCAPE
        p.err_off = p.pos
        return -1
    }
    let c = p.pat[p.pos]
    p.pos += 1
    if c == 110 { return 10 } // \n
    if c == 114 { return 13 } // \r
    if c == 116 { return 9 }  // \t
    if c == 102 { return 12 } // \f
    if c == 118 { return 11 } // \v
    if c == 48 { return 0 }   // \0
    if c == 120 {             // \xHH
        if p.pos + 2 > p.plen {
            p.err_code = RE_INVALID_HEX
            p.err_off = p.pos - 2
            return -1
        }
        let h0 = hex_nib(p.pat[p.pos])
        let h1 = hex_nib(p.pat[p.pos + 1])
        if h0 < 0 || h1 < 0 {
            p.err_code = RE_INVALID_HEX
            p.err_off = p.pos - 2
            return -1
        }
        p.pos += 2
        return (h0 << 4) | h1
    }
    c
}

fn parse_char_class(mut p: ReParser, mut classes: Vec) -> i64 {
    // `p.pos` points at `[`
    let start_off = p.pos
    p.pos += 1
    var negated = false
    if p.pos < p.plen && p.pat[p.pos] == 94 {
        negated = true
        p.pos += 1
    }
    var bm = Vec.zeroed(4)
    var first = true
    var closed = false

    while p.pos < p.plen {
        let c = p.pat[p.pos]
        if c == 93 && !first {
            p.pos += 1
            closed = true
            break
        }
        first = false

        // Check POSIX character class `[:name:]`
        if c == 91 && p.pos + 2 < p.plen && p.pat[p.pos + 1] == 58 {
            var q = p.pos + 2
            var found_end = false
            while q + 1 < p.plen {
                if p.pat[q] == 58 && p.pat[q + 1] == 93 {
                    found_end = true
                    break
                }
                q += 1
            }
            if found_end {
                let nlen = q - (p.pos + 2)
                if !bitmap_add_posix(mut bm, p.pat, p.pos + 2, nlen) {
                    p.err_code = RE_INVALID_POSIX
                    p.err_off = p.pos
                    return -1
                }
                p.pos = q + 2
                continue
            }
        }

        // Parse item (either shorthand class or single byte)
        var lo: i64 = -1
        if c == 92 {
            p.pos += 1
            if p.pos >= p.plen {
                p.err_code = RE_TRAILING_ESCAPE
                p.err_off = p.pos
                return -1
            }
            let ec = p.pat[p.pos]
            if ec == 100 || ec == 68 || ec == 119 || ec == 87 || ec == 115 || ec == 83 {
                p.pos += 1
                let _ = bitmap_add_shorthand(mut bm, ec)
                continue
            }
            lo = parse_escape_byte(mut p)
            if lo < 0 { return -1 }
        } else {
            lo = c
            p.pos += 1
        }

        // Check for range `lo-hi` (only if `-` is NOT immediately followed by `]`)
        if p.pos + 1 < p.plen && p.pat[p.pos] == 45 && p.pat[p.pos + 1] != 93 {
            let dash_off = p.pos
            p.pos += 1
            var hi: i64 = -1
            if p.pat[p.pos] == 92 {
                p.pos += 1
                if p.pos >= p.plen {
                    p.err_code = RE_TRAILING_ESCAPE
                    p.err_off = p.pos
                    return -1
                }
                let ec2 = p.pat[p.pos]
                if ec2 == 100 || ec2 == 68 || ec2 == 119 || ec2 == 87 || ec2 == 115 || ec2 == 83 {
                    p.err_code = RE_INVALID_RANGE
                    p.err_off = dash_off
                    return -1
                }
                hi = parse_escape_byte(mut p)
                if hi < 0 { return -1 }
            } else {
                hi = p.pat[p.pos]
                p.pos += 1
            }
            if hi < lo {
                p.err_code = RE_INVALID_RANGE
                p.err_off = dash_off
                return -1
            }
            bitmap_set_range(mut bm, lo, hi)
        } else {
            bitmap_set_bit(mut bm, lo)
        }
    }

    if !closed {
        p.err_code = RE_UNCLOSED_CLASS
        p.err_off = start_off
        return -1
    }
    if (p.flags & FLAG_I) != 0 {
        bitmap_case_fold_ascii(mut bm)
    }
    if negated {
        bm[0] = bm[0] ^ -1
        bm[1] = bm[1] ^ -1
        bm[2] = bm[2] ^ -1
        bm[3] = bm[3] ^ -1
    }
    let cid = push_class_bitmap(mut classes, bm)
    ast_push(mut p, AST_CLASS, cid, 0)
}

// Try parsing `{m}`, `{m,}`, `{m,n}` starting at `{`.
// Returns: `1` if valid quantifier parsed (updating `p.pos`, `out_min`, `out_max`),
//          `0` if `{` is a plain literal (not a quantifier, leaving `p.pos` unchanged),
//         `-1` if malformed quantifier (setting `p.err_code` / `p.err_off`).
fn try_parse_brace_quant(mut p: ReParser, mut out_min: i64, mut out_max: i64) -> i64 {
    let start = p.pos
    var q = start + 1
    if q >= p.plen || p.pat[q] < 48 || p.pat[q] > 57 {
        return 0
    }
    var m: i64 = 0
    while q < p.plen && p.pat[q] >= 48 && p.pat[q] <= 57 {
        if m <= MAX_REPEAT_BOUND { m = m * 10 + (p.pat[q] - 48) }
        q += 1
    }
    if q >= p.plen {
        return 0
    }
    if p.pat[q] == 125 {
        // `{m}`
        if m > MAX_REPEAT_BOUND {
            p.err_code = RE_BAD_REPEAT
            p.err_off = start
            return -1
        }
        p.pos = q + 1
        out_min = m
        out_max = m
        return 1
    }
    if p.pat[q] != 44 {
        return 0
    }
    q += 1
    if q >= p.plen {
        return 0
    }
    if p.pat[q] == 125 {
        // `{m,}`
        if m > MAX_REPEAT_BOUND {
            p.err_code = RE_BAD_REPEAT
            p.err_off = start
            return -1
        }
        p.pos = q + 1
        out_min = m
        out_max = -1
        return 1
    }
    if p.pat[q] < 48 || p.pat[q] > 57 {
        return 0
    }
    var n: i64 = 0
    while q < p.plen && p.pat[q] >= 48 && p.pat[q] <= 57 {
        if n <= MAX_REPEAT_BOUND { n = n * 10 + (p.pat[q] - 48) }
        q += 1
    }
    if q >= p.plen || p.pat[q] != 125 {
        return 0
    }
    if m > MAX_REPEAT_BOUND || n > MAX_REPEAT_BOUND || n < m {
        p.err_code = RE_BAD_REPEAT
        p.err_off = start
        return -1
    }
    p.pos = q + 1
    out_min = m
    out_max = n
    1
}

fn parse_atom(mut p: ReParser, mut classes: Vec) -> i64 {
    let c = p.pat[p.pos]
    if c == 94 { // ^
        p.pos += 1
        let mflag = if (p.flags & FLAG_M) != 0 { 1 } else { 0 }
        return ast_push(mut p, AST_ASSERT, OP_ASSERT_BOL, mflag)
    }
    if c == 36 { // $
        p.pos += 1
        let mflag = if (p.flags & FLAG_M) != 0 { 1 } else { 0 }
        return ast_push(mut p, AST_ASSERT, OP_ASSERT_EOL, mflag)
    }
    if c == 46 { // .
        p.pos += 1
        let sflag = if (p.flags & FLAG_S) != 0 { 1 } else { 0 }
        return ast_push(mut p, AST_ANY, sflag, 0)
    }
    if c == 42 || c == 43 || c == 63 { // unattached *, +, ?
        p.err_code = RE_BAD_QUANTIFIER
        p.err_off = p.pos
        return -1
    }
    if c == 123 { // `{` — reject if valid quantifier with nothing to repeat, else literal `{`
        var tm: i64 = 0
        var tn: i64 = 0
        let saved = p.pos
        let bq = try_parse_brace_quant(mut p, mut tm, mut tn)
        if bq != 0 {
            p.err_code = RE_BAD_QUANTIFIER
            p.err_off = saved
            return -1
        }
        p.pos = saved + 1
        return ast_push(mut p, AST_CHAR, 123, 0)
    }
    if c == 91 { // `[`
        return parse_char_class(mut p, mut classes)
    }
    if c == 92 { // `\`
        p.pos += 1
        if p.pos >= p.plen {
            p.err_code = RE_TRAILING_ESCAPE
            p.err_off = p.pos - 1
            return -1
        }
        let ec = p.pat[p.pos]
        if ec == 98 { // \b
            p.pos += 1
            return ast_push(mut p, AST_ASSERT, OP_ASSERT_WORD, 0)
        }
        if ec == 66 { // \B
            p.pos += 1
            return ast_push(mut p, AST_ASSERT, OP_ASSERT_NONWORD, 0)
        }
        if ec == 65 { // \A
            p.pos += 1
            return ast_push(mut p, AST_ASSERT, OP_ASSERT_BOL, 0)
        }
        if ec == 122 { // \z
            p.pos += 1
            return ast_push(mut p, AST_ASSERT, OP_ASSERT_EOL, 0)
        }
        if ec == 100 || ec == 68 || ec == 119 || ec == 87 || ec == 115 || ec == 83 {
            p.pos += 1
            var bm = Vec.zeroed(4)
            let _ = bitmap_add_shorthand(mut bm, ec)
            let cid = push_class_bitmap(mut classes, bm)
            return ast_push(mut p, AST_CLASS, cid, 0)
        }
        let b = parse_escape_byte(mut p)
        if b < 0 { return -1 }
        if (p.flags & FLAG_I) != 0 && is_ascii_alpha(b) {
            return ast_push(mut p, AST_CHAR, b | 32, 1)
        }
        return ast_push(mut p, AST_CHAR, b, 0)
    }
    if c == 40 { // `(`
        if p.depth >= MAX_PARSE_DEPTH {
            p.err_code = RE_MAX_DEPTH
            p.err_off = p.pos
            return -1
        }
        let open_off = p.pos
        p.pos += 1
        if p.pos < p.plen && p.pat[p.pos] == 63 {
            // `(?...)`
            p.pos += 1
            if p.pos >= p.plen {
                p.err_code = RE_INVALID_GROUP
                p.err_off = open_off
                return -1
            }
            if p.pat[p.pos] == 58 {
                // Non-capturing group `(?:...)`
                p.pos += 1
                let saved_flags = p.flags
                p.depth += 1
                let inner = parse_alt(mut p, mut classes)
                p.depth -= 1
                p.flags = saved_flags
                if inner < 0 { return -1 }
                if p.pos >= p.plen || p.pat[p.pos] != 41 {
                    p.err_code = RE_UNMATCHED_LPAREN
                    p.err_off = open_off
                    return -1
                }
                p.pos += 1
                return ast_push(mut p, AST_GROUP, inner, 0)
            }
            // Inline flags `(?ims-ims)` or scoped `(?ims-ims:...)`
            var add_f: i64 = 0
            var clr_f: i64 = 0
            var neg_mode = false
            var seen_flag = false
            while p.pos < p.plen {
                let fc = p.pat[p.pos]
                if fc == 45 { // `-`
                    if neg_mode {
                        p.err_code = RE_INVALID_GROUP
                        p.err_off = p.pos
                        return -1
                    }
                    neg_mode = true
                    p.pos += 1
                } else if fc == 105 { // `i`
                    seen_flag = true
                    if neg_mode { clr_f = clr_f | FLAG_I } else { add_f = add_f | FLAG_I }
                    p.pos += 1
                } else if fc == 109 { // `m`
                    seen_flag = true
                    if neg_mode { clr_f = clr_f | FLAG_M } else { add_f = add_f | FLAG_M }
                    p.pos += 1
                } else if fc == 115 { // `s`
                    seen_flag = true
                    if neg_mode { clr_f = clr_f | FLAG_S } else { add_f = add_f | FLAG_S }
                    p.pos += 1
                } else {
                    break
                }
            }
            if !seen_flag || p.pos >= p.plen {
                p.err_code = RE_INVALID_GROUP
                p.err_off = open_off
                return -1
            }
            let term = p.pat[p.pos]
            if term == 41 {
                // Standalone `(?i)` — mutates flags for remainder of enclosing group
                p.pos += 1
                p.flags = (p.flags | add_f) & (clr_f ^ -1)
                return ATOM_FLAG_ONLY
            }
            if term == 58 {
                // Scoped `(?i:...)`
                p.pos += 1
                let saved_flags = p.flags
                p.flags = (p.flags | add_f) & (clr_f ^ -1)
                p.depth += 1
                let inner = parse_alt(mut p, mut classes)
                p.depth -= 1
                p.flags = saved_flags
                if inner < 0 { return -1 }
                if p.pos >= p.plen || p.pat[p.pos] != 41 {
                    p.err_code = RE_UNMATCHED_LPAREN
                    p.err_off = open_off
                    return -1
                }
                p.pos += 1
                return ast_push(mut p, AST_GROUP, inner, 0)
            }
            p.err_code = RE_INVALID_GROUP
            p.err_off = open_off
            return -1
        }
        // Standard capturing group `(...)`
        p.num_groups += 1
        let gid = p.num_groups
        let saved_flags = p.flags
        p.depth += 1
        let inner = parse_alt(mut p, mut classes)
        p.depth -= 1
        p.flags = saved_flags
        if inner < 0 { return -1 }
        if p.pos >= p.plen || p.pat[p.pos] != 41 {
            p.err_code = RE_UNMATCHED_LPAREN
            p.err_off = open_off
            return -1
        }
        p.pos += 1
        return ast_push(mut p, AST_GROUP, inner, gid)
    }

    // Literal byte
    p.pos += 1
    if (p.flags & FLAG_I) != 0 && is_ascii_alpha(c) {
        return ast_push(mut p, AST_CHAR, c | 32, 1)
    }
    ast_push(mut p, AST_CHAR, c, 0)
}

fn parse_quantified(mut p: ReParser, mut classes: Vec) -> i64 {
    let atom = parse_atom(mut p, mut classes)
    if atom == -1 { return -1 }
    if atom == ATOM_FLAG_ONLY {
        if p.pos < p.plen {
            let nx = p.pat[p.pos]
            if nx == 42 || nx == 43 || nx == 63 {
                p.err_code = RE_BAD_QUANTIFIER
                p.err_off = p.pos
                return -1
            }
        }
        return ATOM_FLAG_ONLY
    }

    if p.pos >= p.plen { return atom }
    let q = p.pat[p.pos]
    var qmin: i64 = 0
    var qmax: i64 = -1
    var has_q = false
    if q == 42 { // `*`
        p.pos += 1; qmin = 0; qmax = -1; has_q = true
    } else if q == 43 { // `+`
        p.pos += 1; qmin = 1; qmax = -1; has_q = true
    } else if q == 63 { // `?`
        p.pos += 1; qmin = 0; qmax = 1; has_q = true
    } else if q == 123 { // `{m,n}`
        let r = try_parse_brace_quant(mut p, mut qmin, mut qmax)
        if r < 0 { return -1 }
        if r > 0 { has_q = true }
    }
    if !has_q { return atom }

    var greedy: i64 = 1
    if p.pos < p.plen && p.pat[p.pos] == 63 {
        greedy = 0
        p.pos += 1
    }
    // Reject double-quantifiers like `a**`, `a+*`, `a*?+`
    if p.pos < p.plen {
        let nx = p.pat[p.pos]
        if nx == 42 || nx == 43 || nx == 63 {
            p.err_code = RE_BAD_QUANTIFIER
            p.err_off = p.pos
            return -1
        }
    }
    let max_enc = if qmax < 0 { 0 } else { qmax + 1 }
    let packed = (greedy << 48) | ((max_enc & MASK24) << 24) | (qmin & MASK24)
    ast_push(mut p, AST_QUANT, atom, packed)
}

fn parse_concat(mut p: ReParser, mut classes: Vec) -> i64 {
    var items = Vec.with_capacity(8)
    while p.pos < p.plen {
        let c = p.pat[p.pos]
        if c == 41 || c == 124 { break } // `)` or `|`
        let node = parse_quantified(mut p, mut classes)
        if node == -1 { return -1 }
        if node != ATOM_FLAG_ONLY {
            items.push(node)
        }
    }
    let n = items.len()
    if n == 0 { return ast_push(mut p, AST_EMPTY, 0, 0) }
    if n == 1 { return items[0] }
    var ch = p.ast_ch
    let start = ch.len()
    var i: i64 = 0
    while i < n { ch.push(items[i]); i += 1 }
    ast_push(mut p, AST_CONCAT, start, n)
}

fn parse_alt(mut p: ReParser, mut classes: Vec) -> i64 {
    let first = parse_concat(mut p, mut classes)
    if first < 0 { return -1 }
    if p.pos >= p.plen || p.pat[p.pos] != 124 {
        return first
    }
    var branches = Vec.with_capacity(4)
    branches.push(first)
    while p.pos < p.plen && p.pat[p.pos] == 124 {
        p.pos += 1
        let b = parse_concat(mut p, mut classes)
        if b < 0 { return -1 }
        branches.push(b)
    }
    var ch = p.ast_ch
    let start = ch.len()
    let n = branches.len()
    var i: i64 = 0
    while i < n { ch.push(branches[i]); i += 1 }
    ast_push(mut p, AST_ALT, start, n)
}

// ---------------------------------------------------------------------------
// AST -> Bytecode Compiler + Anchor & Literal-Prefix Analysis
// ---------------------------------------------------------------------------

fn ast_is_start_anchored(p: ReParser, nid: i64) -> bool {
    let k = p.ast_kind[nid]
    if k == AST_ASSERT {
        // Non-multiline `^` or `\A`
        return p.ast_a0[nid] == OP_ASSERT_BOL && p.ast_a1[nid] == 0
    }
    if k == AST_GROUP {
        return ast_is_start_anchored(p, p.ast_a0[nid])
    }
    if k == AST_CONCAT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        if cnt <= 0 { return false }
        return ast_is_start_anchored(p, p.ast_ch[st])
    }
    if k == AST_ALT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        if cnt <= 0 { return false }
        var i: i64 = 0
        while i < cnt {
            if !ast_is_start_anchored(p, p.ast_ch[st + i]) { return false }
            i += 1
        }
        return true
    }
    false
}

// Extracts leading exact literal bytes (returns `true` if whole node is exact literal and caller can continue)
fn ast_extract_prefix(p: ReParser, nid: i64, mut prefix: Bytes) -> bool {
    if prefix.len() >= 64 { return false }
    let k = p.ast_kind[nid]
    if k == AST_EMPTY { return true }
    if k == AST_ASSERT {
        // Leading `^` or `\A` does not consume bytes; allow continuing into literal prefix!
        return p.ast_a0[nid] == OP_ASSERT_BOL && p.ast_a1[nid] == 0
    }
    if k == AST_CHAR {
        if p.ast_a1[nid] != 0 { return false } // skip case-insensitive
        prefix.push(p.ast_a0[nid])
        return true
    }
    if k == AST_GROUP {
        return ast_extract_prefix(p, p.ast_a0[nid], mut prefix)
    }
    if k == AST_CONCAT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        var i: i64 = 0
        while i < cnt {
            if !ast_extract_prefix(p, p.ast_ch[st + i], mut prefix) { return false }
            i += 1
        }
        return true
    }
    if k == AST_QUANT {
        let child = p.ast_a0[nid]
        let packed = p.ast_a1[nid]
        let qmin = packed & MASK24
        let max_enc = bits.lshr(packed, 24) & MASK24
        if qmin <= 0 { return false }
        // Only repeat single-char literal prefix
        if p.ast_kind[child] == AST_CHAR && p.ast_a1[child] == 0 {
            let b = p.ast_a0[child]
            var i: i64 = 0
            while i < qmin && prefix.len() < 64 {
                prefix.push(b)
                i += 1
            }
            return max_enc == qmin + 1
        }
        return false
    }
    false
}

fn compile_ast(p: ReParser, nid: i64, mut prog: Vec) -> bool {
    if prog.len() >= MAX_PROG_INSTS { return false }
    let k = p.ast_kind[nid]
    if k == AST_EMPTY { return true }
    if k == AST_CHAR {
        prog.push(pack_inst(OP_CHAR, p.ast_a0[nid], p.ast_a1[nid]))
        return true
    }
    if k == AST_ANY {
        prog.push(pack_inst(OP_ANY, p.ast_a0[nid], 0))
        return true
    }
    if k == AST_CLASS {
        prog.push(pack_inst(OP_CLASS, p.ast_a0[nid], 0))
        return true
    }
    if k == AST_ASSERT {
        prog.push(pack_inst(p.ast_a0[nid], p.ast_a1[nid], 0))
        return true
    }
    if k == AST_GROUP {
        let child = p.ast_a0[nid]
        let gid = p.ast_a1[nid]
        if gid > 0 { prog.push(pack_inst(OP_SAVE, gid * 2, 0)) }
        if !compile_ast(p, child, mut prog) { return false }
        if gid > 0 { prog.push(pack_inst(OP_SAVE, gid * 2 + 1, 0)) }
        return true
    }
    if k == AST_CONCAT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        var i: i64 = 0
        while i < cnt {
            if !compile_ast(p, p.ast_ch[st + i], mut prog) { return false }
            i += 1
        }
        return true
    }
    if k == AST_ALT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        if cnt <= 0 { return true }
        if cnt == 1 { return compile_ast(p, p.ast_ch[st], mut prog) }
        var jmps = Vec.with_capacity(cnt)
        var i: i64 = 0
        while i < cnt - 1 {
            let split_pc = prog.len()
            prog.push(0)
            let b_start = prog.len()
            if !compile_ast(p, p.ast_ch[st + i], mut prog) { return false }
            let jmp_pc = prog.len()
            prog.push(0)
            jmps.push(jmp_pc)
            let next_start = prog.len()
            prog[split_pc] = pack_inst(OP_SPLIT, b_start, next_start)
            i += 1
        }
        if !compile_ast(p, p.ast_ch[st + cnt - 1], mut prog) { return false }
        let end_pc = prog.len()
        i = 0
        while i < jmps.len() {
            prog[jmps[i]] = pack_inst(OP_JMP, end_pc, 0)
            i += 1
        }
        return true
    }
    if k == AST_QUANT {
        let child = p.ast_a0[nid]
        let packed = p.ast_a1[nid]
        let qmin = packed & MASK24
        let max_enc = bits.lshr(packed, 24) & MASK24
        let greedy = bits.lshr(packed, 48) & 1

        if max_enc == 0 {
            // Unbounded: `{qmin,}` (`*` when qmin==0, `+` when qmin==1)
            if qmin == 0 {
                let split_pc = prog.len()
                prog.push(0)
                let body_pc = prog.len()
                if !compile_ast(p, child, mut prog) { return false }
                prog.push(pack_inst(OP_JMP, split_pc, 0))
                let after_pc = prog.len()
                if greedy != 0 {
                    prog[split_pc] = pack_inst(OP_SPLIT, body_pc, after_pc)
                } else {
                    prog[split_pc] = pack_inst(OP_SPLIT, after_pc, body_pc)
                }
                return prog.len() < MAX_PROG_INSTS
            }
            // qmin >= 1: emit (qmin - 1) copies, then one copy with trailing loop split
            var i: i64 = 0
            while i < qmin - 1 {
                if !compile_ast(p, child, mut prog) { return false }
                i += 1
            }
            let loop_pc = prog.len()
            if !compile_ast(p, child, mut prog) { return false }
            let split_pc = prog.len()
            let after_pc = split_pc + 1
            if greedy != 0 {
                prog.push(pack_inst(OP_SPLIT, loop_pc, after_pc))
            } else {
                prog.push(pack_inst(OP_SPLIT, after_pc, loop_pc))
            }
            return prog.len() < MAX_PROG_INSTS
        }

        // Bounded `{qmin, qmax}` where qmax = max_enc - 1
        let qmax = max_enc - 1
        var i: i64 = 0
        while i < qmin {
            if !compile_ast(p, child, mut prog) { return false }
            i += 1
        }
        let rem = qmax - qmin
        i = 0
        while i < rem {
            let split_pc = prog.len()
            prog.push(0)
            let body_pc = prog.len()
            if !compile_ast(p, child, mut prog) { return false }
            let after_pc = prog.len()
            if greedy != 0 {
                prog[split_pc] = pack_inst(OP_SPLIT, body_pc, after_pc)
            } else {
                prog[split_pc] = pack_inst(OP_SPLIT, after_pc, body_pc)
            }
            i += 1
        }
        return prog.len() < MAX_PROG_INSTS
    }
    true
}

// ---------------------------------------------------------------------------
// Required Inner-Literal, Start-Byte Bitmap, and Fast Direct Executor Compiler
// ---------------------------------------------------------------------------

fn ast_min_len(p: ReParser, nid: i64) -> i64 {
    let k = p.ast_kind[nid]
    if k == AST_EMPTY || k == AST_ASSERT { return 0 }
    if k == AST_CHAR || k == AST_ANY || k == AST_CLASS { return 1 }
    if k == AST_GROUP { return ast_min_len(p, p.ast_a0[nid]) }
    if k == AST_CONCAT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        var tot: i64 = 0
        var i: i64 = 0
        while i < cnt {
            tot += ast_min_len(p, p.ast_ch[st + i])
            if tot > 1000000 { return 1000000 }
            i += 1
        }
        return tot
    }
    if k == AST_ALT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        if cnt <= 0 { return 0 }
        var best = ast_min_len(p, p.ast_ch[st])
        var i: i64 = 1
        while i < cnt {
            let v = ast_min_len(p, p.ast_ch[st + i])
            if v < best { best = v }
            i += 1
        }
        return best
    }
    if k == AST_QUANT {
        let qmin = p.ast_a1[nid] & MASK24
        if qmin <= 0 { return 0 }
        let c = ast_min_len(p, p.ast_a0[nid])
        let prod = qmin * c
        return if prod > 1000000 { 1000000 } else { prod }
    }
    0
}

fn ast_collect_bytes(p: ReParser, classes: Vec, nid: i64, mut bm: Vec) {
    let k = p.ast_kind[nid]
    if k == AST_EMPTY || k == AST_ASSERT { return }
    if k == AST_CHAR {
        let ch = p.ast_a0[nid]
        bitmap_set_bit(mut bm, ch)
        if p.ast_a1[nid] != 0 && ch >= 97 && ch <= 122 {
            bitmap_set_bit(mut bm, ch - 32)
        }
        return
    }
    if k == AST_ANY {
        bm[0] = -1
        bm[1] = -1
        bm[2] = -1
        bm[3] = -1
        if p.ast_a0[nid] == 0 {
            bm[0] = bm[0] & (~(1 << 10))
        }
        return
    }
    if k == AST_CLASS {
        let cid = p.ast_a0[nid]
        bm[0] = bm[0] | classes[cid << 2]
        bm[1] = bm[1] | classes[(cid << 2) + 1]
        bm[2] = bm[2] | classes[(cid << 2) + 2]
        bm[3] = bm[3] | classes[(cid << 2) + 3]
        return
    }
    if k == AST_GROUP {
        ast_collect_bytes(p, classes, p.ast_a0[nid], mut bm)
        return
    }
    if k == AST_CONCAT || k == AST_ALT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        var i: i64 = 0
        while i < cnt {
            ast_collect_bytes(p, classes, p.ast_ch[st + i], mut bm)
            i += 1
        }
        return
    }
    if k == AST_QUANT {
        let max_enc = bits.lshr(p.ast_a1[nid], 24) & MASK24
        if max_enc == 1 { return } // {0,0}
        ast_collect_bytes(p, classes, p.ast_a0[nid], mut bm)
    }
}

fn ast_flatten_top(p: ReParser, nid: i64, mut out: Vec) {
    let k = p.ast_kind[nid]
    if k == AST_EMPTY { return }
    if k == AST_GROUP {
        ast_flatten_top(p, p.ast_a0[nid], mut out)
        return
    }
    if k == AST_CONCAT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        var i: i64 = 0
        while i < cnt {
            ast_flatten_top(p, p.ast_ch[st + i], mut out)
            i += 1
        }
        return
    }
    out.push(nid)
}

fn ast_extract_inner_lit(p: ReParser, classes: Vec, root: i64, mut inner_lit: Bytes, mut before_bm: Vec) -> i64 {
    var nodes = Vec.with_capacity(16)
    ast_flatten_top(p, root, mut nodes)
    let nn = nodes.len()
    var best_start: i64 = -1
    var best_len: i64 = 0
    var i: i64 = 0
    while i < nn {
        let nid = nodes[i]
        if p.ast_kind[nid] == AST_CHAR && p.ast_a1[nid] == 0 {
            let run_start = i
            var run_len: i64 = 0
            while i < nn && run_len < 64 && p.ast_kind[nodes[i]] == AST_CHAR && p.ast_a1[nodes[i]] == 0 {
                run_len += 1
                i += 1
            }
            if run_len > best_len {
                best_len = run_len
                best_start = run_start
            }
        } else {
            i += 1
        }
    }
    if best_start < 0 || best_len <= 0 { return -1 }
    var j: i64 = 0
    while j < best_len {
        inner_lit.push(p.ast_a0[nodes[best_start + j]])
        j += 1
    }
    var min_off: i64 = 0
    j = 0
    while j < best_start {
        min_off += ast_min_len(p, nodes[j])
        ast_collect_bytes(p, classes, nodes[j], mut before_bm)
        j += 1
    }
    min_off
}

// Returns true if `nid` is strictly non-nullable and all valid first bytes are collected in `bm`.
fn ast_first_bytes(p: ReParser, classes: Vec, nid: i64, mut bm: Vec) -> bool {
    let k = p.ast_kind[nid]
    if k == AST_EMPTY || k == AST_ASSERT { return false }
    if k == AST_CHAR {
        let ch = p.ast_a0[nid]
        bitmap_set_bit(mut bm, ch)
        if p.ast_a1[nid] != 0 && ch >= 97 && ch <= 122 { bitmap_set_bit(mut bm, ch - 32) }
        return true
    }
    if k == AST_ANY {
        bm[0] = -1; bm[1] = -1; bm[2] = -1; bm[3] = -1
        if p.ast_a0[nid] == 0 { bm[0] = bm[0] & (~(1 << 10)) }
        return true
    }
    if k == AST_CLASS {
        let cid = p.ast_a0[nid]
        bm[0] = bm[0] | classes[cid << 2]
        bm[1] = bm[1] | classes[(cid << 2) + 1]
        bm[2] = bm[2] | classes[(cid << 2) + 2]
        bm[3] = bm[3] | classes[(cid << 2) + 3]
        return true
    }
    if k == AST_GROUP { return ast_first_bytes(p, classes, p.ast_a0[nid], mut bm) }
    if k == AST_CONCAT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        var i: i64 = 0
        while i < cnt {
            if ast_first_bytes(p, classes, p.ast_ch[st + i], mut bm) { return true }
            i += 1
        }
        return false
    }
    if k == AST_ALT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        if cnt <= 0 { return false }
        var i: i64 = 0
        while i < cnt {
            if !ast_first_bytes(p, classes, p.ast_ch[st + i], mut bm) { return false }
            i += 1
        }
        return true
    }
    if k == AST_QUANT {
        let qmin = p.ast_a1[nid] & MASK24
        if qmin <= 0 {
            let _ = ast_first_bytes(p, classes, p.ast_a0[nid], mut bm)
            return false
        }
        return ast_first_bytes(p, classes, p.ast_a0[nid], mut bm)
    }
    false
}

fn extract_lit_bytes(p: ReParser, nid: i64, mut out: Bytes) -> bool {
    let k = p.ast_kind[nid]
    if k == AST_EMPTY { return true }
    if k == AST_CHAR {
        if p.ast_a1[nid] != 0 { return false }
        out.push(p.ast_a0[nid])
        return true
    }
    if k == AST_GROUP {
        if p.ast_a1[nid] != 0 { return false }
        return extract_lit_bytes(p, p.ast_a0[nid], mut out)
    }
    if k == AST_CONCAT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        var i: i64 = 0
        while i < cnt {
            if !extract_lit_bytes(p, p.ast_ch[st + i], mut out) { return false }
            i += 1
        }
        return true
    }
    false
}

fn collect_alt_nodes(p: ReParser, nid: i64, mut out: Vec) -> bool {
    if p.ast_kind[nid] == AST_ALT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        var i: i64 = 0
        while i < cnt {
            if !collect_alt_nodes(p, p.ast_ch[st + i], mut out) { return false }
            i += 1
        }
        return true
    }
    if out.len() >= 16 { return false }
    out.push(nid)
    true
}

fn emit_fast_ast(p: ReParser, nid: i64, mut ops: Vec, mut fast_lits: Bytes) -> bool {
    let k = p.ast_kind[nid]
    if k == AST_EMPTY { return true }
    if k == AST_CHAR {
        ops.push(pack_inst(FOP_CHAR, p.ast_a0[nid], p.ast_a1[nid]))
        return true
    }
    if k == AST_ANY {
        ops.push(pack_inst(FOP_ANY, p.ast_a0[nid], 0))
        return true
    }
    if k == AST_CLASS {
        ops.push(pack_inst(FOP_CLASS, p.ast_a0[nid], 0))
        return true
    }
    if k == AST_ASSERT {
        ops.push(pack_inst(FOP_ASSERT, p.ast_a0[nid], p.ast_a1[nid]))
        return true
    }
    if k == AST_GROUP {
        let child = p.ast_a0[nid]
        let gid = p.ast_a1[nid]
        if gid > 0 { ops.push(pack_inst(FOP_SAVE, gid * 2, 0)) }
        if !emit_fast_ast(p, child, mut ops, mut fast_lits) { return false }
        if gid > 0 { ops.push(pack_inst(FOP_SAVE, gid * 2 + 1, 0)) }
        return true
    }
    if k == AST_CONCAT {
        let st = p.ast_a0[nid]
        let cnt = p.ast_a1[nid]
        var i: i64 = 0
        while i < cnt {
            if !emit_fast_ast(p, p.ast_ch[st + i], mut ops, mut fast_lits) { return false }
            i += 1
        }
        return true
    }
    if k == AST_ALT {
        var branches = Vec.with_capacity(8)
        if !collect_alt_nodes(p, nid, mut branches) { return false }
        let nb = branches.len()
        if nb < 2 || nb > 16 { return false }
        let off = fast_lits.len()
        fast_lits.push(nb)
        var first_len: i64 = -1
        var uniform: i64 = 1
        var tmp = Bytes.with_capacity(16)
        var bi: i64 = 0
        while bi < nb {
            tmp.clear()
            if !extract_lit_bytes(p, branches[bi], mut tmp) { return false }
            let blen = tmp.len()
            if blen <= 0 || blen > 255 { return false }
            if first_len < 0 { first_len = blen }
            else if blen != first_len { uniform = 0 }
            fast_lits.push(blen)
            var ci: i64 = 0
            while ci < blen {
                fast_lits.push(tmp[ci])
                ci += 1
            }
            bi += 1
        }
        ops.push(pack_inst(FOP_ALT_LIT, off, uniform))
        return true
    }
    if k == AST_QUANT {
        let child = p.ast_a0[nid]
        let packed = p.ast_a1[nid]
        let qmin = packed & MASK24
        let max_enc = bits.lshr(packed, 24) & MASK24
        let greedy = bits.lshr(packed, 48) & 1
        if greedy == 0 || qmin > 4095 || max_enc > 4095 { return false }
        let qarg = qmin | (max_enc << 12)
        let ck = p.ast_kind[child]
        if ck == AST_CHAR && p.ast_a1[child] == 0 {
            ops.push(pack_inst(FOP_REP_CHAR, p.ast_a0[child], qarg))
            return true
        }
        if ck == AST_CLASS {
            ops.push(pack_inst(FOP_REP_CLASS, p.ast_a0[child], qarg))
            return true
        }
        if ck == AST_ANY {
            ops.push(pack_inst(FOP_REP_ANY, p.ast_a0[child], qarg))
            return true
        }
        return false
    }
    false
}

fn compile_fast_ops(p: ReParser, classes: Vec, root: i64, mut fast_ops: Vec, mut fast_lits: Bytes) -> bool {
    var raw = Vec.with_capacity(32)
    raw.push(pack_inst(FOP_SAVE, 0, 0))
    if !emit_fast_ast(p, root, mut raw, mut fast_lits) {
        fast_lits.clear()
        return false
    }
    raw.push(pack_inst(FOP_SAVE, 1, 0))

    // Coalesce consecutive case-sensitive FOP_CHARs into bulk FOP_LIT slices
    var i: i64 = 0
    let rn = raw.len()
    while i < rn {
        let w = raw[i]
        if inst_op(w) == FOP_CHAR && inst_a2(w) == 0 {
            var run_end = i + 1
            while run_end < rn && inst_op(raw[run_end]) == FOP_CHAR && inst_a2(raw[run_end]) == 0 {
                run_end += 1
            }
            let rlen = run_end - i
            if rlen >= 2 {
                let off = fast_lits.len()
                var k = i
                while k < run_end {
                    fast_lits.push(inst_a1(raw[k]))
                    k += 1
                }
                fast_ops.push(pack_inst(FOP_LIT, off, rlen))
            } else {
                fast_ops.push(w)
            }
            i = run_end
        } else {
            fast_ops.push(w)
            i += 1
        }
    }

    // Verify every greedy repeat is 100% disjoint from the immediately following token
    // (or at end of pattern), guaranteeing zero backtracking and exact leftmost-first semantics.
    let fn_len = fast_ops.len()
    var rbm = Vec.zeroed(4)
    var nbm = Vec.zeroed(4)
    i = 0
    while i < fn_len {
        let w = fast_ops[i]
        let op = inst_op(w)
        if op == FOP_REP_CHAR || op == FOP_REP_CLASS || op == FOP_REP_ANY {
            rbm[0] = 0; rbm[1] = 0; rbm[2] = 0; rbm[3] = 0
            if op == FOP_REP_CHAR {
                bitmap_set_bit(mut rbm, inst_a1(w))
            } else if op == FOP_REP_CLASS {
                let cid = inst_a1(w)
                rbm[0] = classes[cid << 2]
                rbm[1] = classes[(cid << 2) + 1]
                rbm[2] = classes[(cid << 2) + 2]
                rbm[3] = classes[(cid << 2) + 3]
            } else {
                rbm[0] = -1; rbm[1] = -1; rbm[2] = -1; rbm[3] = -1
                if inst_a1(w) == 0 { rbm[0] = rbm[0] & (~(1 << 10)) }
            }
            var j = i + 1
            while j < fn_len && inst_op(fast_ops[j]) == FOP_SAVE { j += 1 }
            if j < fn_len {
                let nw = fast_ops[j]
                let nop = inst_op(nw)
                nbm[0] = 0; nbm[1] = 0; nbm[2] = 0; nbm[3] = 0
                if nop == FOP_LIT {
                    bitmap_set_bit(mut nbm, fast_lits[inst_a1(nw)])
                } else if nop == FOP_CHAR {
                    let ch = inst_a1(nw)
                    bitmap_set_bit(mut nbm, ch)
                    if inst_a2(nw) != 0 && ch >= 97 && ch <= 122 { bitmap_set_bit(mut nbm, ch - 32) }
                } else if nop == FOP_CLASS {
                    let cid = inst_a1(nw)
                    nbm[0] = classes[cid << 2]
                    nbm[1] = classes[(cid << 2) + 1]
                    nbm[2] = classes[(cid << 2) + 2]
                    nbm[3] = classes[(cid << 2) + 3]
                } else if nop == FOP_REP_CHAR && (inst_a2(nw) & 4095) >= 1 {
                    bitmap_set_bit(mut nbm, inst_a1(nw))
                } else if nop == FOP_REP_CLASS && (inst_a2(nw) & 4095) >= 1 {
                    let cid = inst_a1(nw)
                    nbm[0] = classes[cid << 2]
                    nbm[1] = classes[(cid << 2) + 1]
                    nbm[2] = classes[(cid << 2) + 2]
                    nbm[3] = classes[(cid << 2) + 3]
                } else if nop == FOP_ALT_LIT {
                    let off = inst_a1(nw)
                    let cnt = fast_lits[off]
                    var lp = off + 1
                    var bi: i64 = 0
                    while bi < cnt {
                        let blen = fast_lits[lp]
                        bitmap_set_bit(mut nbm, fast_lits[lp + 1])
                        lp += 1 + blen
                        bi += 1
                    }
                } else {
                    fast_ops.clear()
                    return false
                }
                if (rbm[0] & nbm[0]) != 0 || (rbm[1] & nbm[1]) != 0 ||
                   (rbm[2] & nbm[2]) != 0 || (rbm[3] & nbm[3]) != 0
                {
                    fast_ops.clear()
                    return false
                }
            }
        } else if op == FOP_ALT_LIT && inst_a2(w) == 0 {
            var j = i + 1
            while j < fn_len && inst_op(fast_ops[j]) == FOP_SAVE { j += 1 }
            if j < fn_len {
                fast_ops.clear()
                return false
            }
        }
        i += 1
    }
    true
}

// ---------------------------------------------------------------------------
// SIMD Literal Fast-Forward Scanner (Zero-Copy `rt_memchr` + `rt_memcmp`)
// ---------------------------------------------------------------------------

@inline
fn find_lit_raw(src_ptr: i64, n: i64, lit_ptr: i64, llen: i64, start: i64) -> i64 {
    if llen <= 0 { return start }
    let first = __mem.load_u8(lit_ptr, 0)
    if llen == 1 {
        if start >= n { return -1 }
        let p = rt_memchr(src_ptr + start, first, n - start)
        return if p != 0 { p - src_ptr } else { -1 }
    }
    let last = __mem.load_u8(lit_ptr, llen - 1)
    let limit = n - llen
    var pos = start
    while pos <= limit {
        let p = rt_memchr(src_ptr + pos, first, limit - pos + 1)
        if p == 0 { return -1 }
        let hit = p - src_ptr
        if __mem.load_u8(src_ptr, hit + llen - 1) == last {
            if llen == 2 || rt_memcmp(src_ptr + hit + 1, lit_ptr + 1, llen - 2) == 0 {
                return hit
            }
        }
        pos = hit + 1
    }
    -1
}

// ---------------------------------------------------------------------------
// Zero-Allocation Fast Deterministic Direct Matcher
// ---------------------------------------------------------------------------

@hot
fn fast_match_at_bool(re: PureRegex, src_ptr: i64, n: i64, sp0: i64) -> bool {
    let ops = re.fast_ops
    let nops = ops.len()
    let classes = re.classes
    let lits_ptr = if re.fast_lits.len() > 0 { __mem.load_i64(__mem.ptr_of(re.fast_lits), 0) } else { 0 }
    var sp = sp0
    var i: i64 = 0
    while i < nops {
        let w = ops[i]
        let op = inst_op(w)
        if op == FOP_LIT {
            let loff = inst_a1(w)
            let llen = inst_a2(w)
            if sp + llen > n || rt_memcmp(src_ptr + sp, lits_ptr + loff, llen) != 0 { return false }
            sp += llen
        } else if op == FOP_CHAR {
            if sp >= n { return false }
            let b = __mem.load_u8(src_ptr, sp)
            let ch = inst_a1(w)
            if b != ch {
                if inst_a2(w) == 0 || (b | 32) != ch || b < 65 || b > 90 { return false }
            }
            sp += 1
        } else if op == FOP_CLASS {
            if sp >= n || !class_test(classes, inst_a1(w), __mem.load_u8(src_ptr, sp)) { return false }
            sp += 1
        } else if op == FOP_ANY {
            if sp >= n { return false }
            if inst_a1(w) == 0 && __mem.load_u8(src_ptr, sp) == 10 { return false }
            sp += 1
        } else if op == FOP_REP_CLASS {
            let cid = inst_a1(w)
            let qarg = inst_a2(w)
            let qmin = qarg & 4095
            let max_enc = bits.lshr(qarg, 12) & 4095
            let start = sp
            let limit = if max_enc == 0 { n } else {
                let lim = start + (max_enc - 1)
                if lim < n { lim } else { n }
            }
            let cbase = cid << 2
            let w0 = classes[cbase]
            let w1 = classes[cbase + 1]
            let w2 = classes[cbase + 2]
            let w3 = classes[cbase + 3]
            while sp < limit {
                let b = __mem.load_u8(src_ptr, sp)
                let wi = bits.lshr(b, 6)
                let word = if wi == 0 { w0 } else if wi == 1 { w1 } else if wi == 2 { w2 } else { w3 }
                if (bits.lshr(word, b & 63) & 1) == 0 { break }
                sp += 1
            }
            if sp - start < qmin { return false }
        } else if op == FOP_REP_CHAR {
            let ch = inst_a1(w)
            let qarg = inst_a2(w)
            let qmin = qarg & 4095
            let max_enc = bits.lshr(qarg, 12) & 4095
            let start = sp
            let limit = if max_enc == 0 { n } else {
                let lim = start + (max_enc - 1)
                if lim < n { lim } else { n }
            }
            while sp < limit && __mem.load_u8(src_ptr, sp) == ch { sp += 1 }
            if sp - start < qmin { return false }
        } else if op == FOP_REP_ANY {
            let dotall = inst_a1(w)
            let qarg = inst_a2(w)
            let qmin = qarg & 4095
            let max_enc = bits.lshr(qarg, 12) & 4095
            let start = sp
            let limit = if max_enc == 0 { n } else {
                let lim = start + (max_enc - 1)
                if lim < n { lim } else { n }
            }
            if dotall != 0 {
                sp = limit
            } else {
                let nl = rt_memchr(src_ptr + sp, 10, limit - sp)
                sp = if nl != 0 { nl - src_ptr } else { limit }
            }
            if sp - start < qmin { return false }
        } else if op == FOP_ASSERT {
            if !assert_holds_raw(inst_a1(w), inst_a2(w), src_ptr, n, sp) { return false }
        } else if op == FOP_ALT_LIT {
            let off = inst_a1(w)
            let cnt = __mem.load_u8(lits_ptr, off)
            var lp = off + 1
            var matched_len: i64 = -1
            var bi: i64 = 0
            while bi < cnt {
                let blen = __mem.load_u8(lits_ptr, lp)
                lp += 1
                if sp + blen <= n && rt_memcmp(src_ptr + sp, lits_ptr + lp, blen) == 0 {
                    matched_len = blen
                    break
                }
                lp += blen
                bi += 1
            }
            if matched_len < 0 { return false }
            sp += matched_len
        }
        i += 1
    }
    true
}

@hot
fn fast_match_at_slots(re: PureRegex, src_ptr: i64, n: i64, sp0: i64, nslots: i64, mut slots: Vec) -> bool {
    let ops = re.fast_ops
    let nops = ops.len()
    let classes = re.classes
    let lits_ptr = if re.fast_lits.len() > 0 { __mem.load_i64(__mem.ptr_of(re.fast_lits), 0) } else { 0 }
    var sp = sp0
    var i: i64 = 0
    while i < nops {
        let w = ops[i]
        let op = inst_op(w)
        if op == FOP_SAVE {
            let sl = inst_a1(w)
            if sl < nslots { slots[sl] = sp }
        } else if op == FOP_LIT {
            let loff = inst_a1(w)
            let llen = inst_a2(w)
            if sp + llen > n || rt_memcmp(src_ptr + sp, lits_ptr + loff, llen) != 0 { return false }
            sp += llen
        } else if op == FOP_CHAR {
            if sp >= n { return false }
            let b = __mem.load_u8(src_ptr, sp)
            let ch = inst_a1(w)
            if b != ch {
                if inst_a2(w) == 0 || (b | 32) != ch || b < 65 || b > 90 { return false }
            }
            sp += 1
        } else if op == FOP_CLASS {
            if sp >= n || !class_test(classes, inst_a1(w), __mem.load_u8(src_ptr, sp)) { return false }
            sp += 1
        } else if op == FOP_ANY {
            if sp >= n { return false }
            if inst_a1(w) == 0 && __mem.load_u8(src_ptr, sp) == 10 { return false }
            sp += 1
        } else if op == FOP_REP_CLASS {
            let cid = inst_a1(w)
            let qarg = inst_a2(w)
            let qmin = qarg & 4095
            let max_enc = bits.lshr(qarg, 12) & 4095
            let start = sp
            let limit = if max_enc == 0 { n } else {
                let lim = start + (max_enc - 1)
                if lim < n { lim } else { n }
            }
            let cbase = cid << 2
            let w0 = classes[cbase]
            let w1 = classes[cbase + 1]
            let w2 = classes[cbase + 2]
            let w3 = classes[cbase + 3]
            while sp < limit {
                let b = __mem.load_u8(src_ptr, sp)
                let wi = bits.lshr(b, 6)
                let word = if wi == 0 { w0 } else if wi == 1 { w1 } else if wi == 2 { w2 } else { w3 }
                if (bits.lshr(word, b & 63) & 1) == 0 { break }
                sp += 1
            }
            if sp - start < qmin { return false }
        } else if op == FOP_REP_CHAR {
            let ch = inst_a1(w)
            let qarg = inst_a2(w)
            let qmin = qarg & 4095
            let max_enc = bits.lshr(qarg, 12) & 4095
            let start = sp
            let limit = if max_enc == 0 { n } else {
                let lim = start + (max_enc - 1)
                if lim < n { lim } else { n }
            }
            while sp < limit && __mem.load_u8(src_ptr, sp) == ch { sp += 1 }
            if sp - start < qmin { return false }
        } else if op == FOP_REP_ANY {
            let dotall = inst_a1(w)
            let qarg = inst_a2(w)
            let qmin = qarg & 4095
            let max_enc = bits.lshr(qarg, 12) & 4095
            let start = sp
            let limit = if max_enc == 0 { n } else {
                let lim = start + (max_enc - 1)
                if lim < n { lim } else { n }
            }
            if dotall != 0 {
                sp = limit
            } else {
                let nl = rt_memchr(src_ptr + sp, 10, limit - sp)
                sp = if nl != 0 { nl - src_ptr } else { limit }
            }
            if sp - start < qmin { return false }
        } else if op == FOP_ASSERT {
            if !assert_holds_raw(inst_a1(w), inst_a2(w), src_ptr, n, sp) { return false }
        } else if op == FOP_ALT_LIT {
            let off = inst_a1(w)
            let cnt = __mem.load_u8(lits_ptr, off)
            var lp = off + 1
            var matched_len: i64 = -1
            var bi: i64 = 0
            while bi < cnt {
                let blen = __mem.load_u8(lits_ptr, lp)
                lp += 1
                if sp + blen <= n && rt_memcmp(src_ptr + sp, lits_ptr + lp, blen) == 0 {
                    matched_len = blen
                    break
                }
                lp += blen
                bi += 1
            }
            if matched_len < 0 { return false }
            sp += matched_len
        }
        i += 1
    }
    true
}

@hot
fn fast_is_match_raw(re: PureRegex, src_ptr: i64, n: i64) -> bool {
    let plen = re.prefix.len()
    if re.anchored != 0 {
        if plen > 0 {
            let pfx_ptr = __mem.load_i64(__mem.ptr_of(re.prefix), 0)
            if plen > n || rt_memcmp(src_ptr, pfx_ptr, plen) != 0 { return false }
        }
        return fast_match_at_bool(re, src_ptr, n, 0)
    }
    if plen > 0 {
        let pfx_ptr = __mem.load_i64(__mem.ptr_of(re.prefix), 0)
        var pos: i64 = 0
        while pos <= n - plen {
            let hit = find_lit_raw(src_ptr, n, pfx_ptr, plen, pos)
            if hit < 0 { return false }
            if fast_match_at_bool(re, src_ptr, n, hit) { return true }
            pos = hit + 1
        }
        return false
    }
    let ilen = re.inner_lit.len()
    if ilen > 0 {
        let lit_ptr = __mem.load_i64(__mem.ptr_of(re.inner_lit), 0)
        let bbm = re.before_bm
        let w0 = bbm[0]; let w1 = bbm[1]; let w2 = bbm[2]; let w3 = bbm[3]
        var lit_pos = re.inner_min_off
        while lit_pos <= n - ilen {
            let hit = find_lit_raw(src_ptr, n, lit_ptr, ilen, lit_pos)
            if hit < 0 { return false }
            var back = hit
            while back > 0 {
                let b = __mem.load_u8(src_ptr, back - 1)
                let wi = bits.lshr(b, 6)
                let word = if wi == 0 { w0 } else if wi == 1 { w1 } else if wi == 2 { w2 } else { w3 }
                if (bits.lshr(word, b & 63) & 1) == 0 { break }
                back -= 1
            }
            if hit - back > 256 {
                return nfa_is_match_raw(re, src_ptr, n)
            }
            var cand = back
            let cend = hit - re.inner_min_off
            var tries: i64 = 0
            while cand <= cend {
                if fast_match_at_bool(re, src_ptr, n, cand) { return true }
                tries += 1
                if tries > 4 { return nfa_is_match_raw(re, src_ptr, n) }
                cand += 1
            }
            lit_pos = hit + 1
        }
        return false
    }
    if re.has_start_bm != 0 {
        let sbm = re.start_bm
        let w0 = sbm[0]; let w1 = sbm[1]; let w2 = sbm[2]; let w3 = sbm[3]
        var sp: i64 = 0
        var tries: i64 = 0
        while sp < n {
            let b = __mem.load_u8(src_ptr, sp)
            let wi = bits.lshr(b, 6)
            let word = if wi == 0 { w0 } else if wi == 1 { w1 } else if wi == 2 { w2 } else { w3 }
            if (bits.lshr(word, b & 63) & 1) != 0 {
                if fast_match_at_bool(re, src_ptr, n, sp) { return true }
                tries += 1
                if tries > 16 { return nfa_is_match_raw(re, src_ptr, n) }
            }
            sp += 1
        }
        return false
    }
    var sp: i64 = 0
    while sp <= n {
        if fast_match_at_bool(re, src_ptr, n, sp) { return true }
        sp += 1
        if sp > 16 { return nfa_is_match_raw(re, src_ptr, n) }
    }
    false
}

// ---------------------------------------------------------------------------
// Thompson NFA Boolean Matcher (Zero-Copy, Guaranteed O(N*M))
// ---------------------------------------------------------------------------

fn nfa_add_eps_raw(
    prog: Vec,
    src_ptr: i64,
    n: i64,
    sp: i64,
    start_pc: i64,
    gen: i64,
    mut visited: Vec,
    mut dst: Vec,
    mut stk: Vec
) -> bool {
    stk.clear()
    stk.push(start_pc)
    while stk.len() > 0 {
        let pc = stk.pop()
        if visited[pc] == gen { continue }
        visited[pc] = gen
        let w = prog[pc]
        let op = inst_op(w)
        if op == OP_MATCH {
            return true
        }
        if op == OP_JMP {
            stk.push(inst_a1(w))
        } else if op == OP_SPLIT {
            stk.push(inst_a2(w))
            stk.push(inst_a1(w))
        } else if op == OP_SAVE {
            stk.push(pc + 1)
        } else if op >= OP_ASSERT_BOL && op <= OP_ASSERT_NONWORD {
            if assert_holds_raw(op, inst_a1(w), src_ptr, n, sp) {
                stk.push(pc + 1)
            }
        } else {
            dst.push(pc)
        }
    }
    false
}

@hot
fn nfa_is_match_raw(re: PureRegex, src_ptr: i64, n: i64) -> bool {
    let prog = re.prog
    let classes = re.classes
    let m = prog.len()
    let plen = re.prefix.len()
    let pfx_ptr = if plen > 0 { __mem.load_i64(__mem.ptr_of(re.prefix), 0) } else { 0 }

    var sp: i64 = 0
    if re.anchored != 0 {
        if plen > 0 {
            if plen > n || rt_memcmp(src_ptr, pfx_ptr, plen) != 0 { return false }
        }
    } else if plen > 0 {
        let hit = find_lit_raw(src_ptr, n, pfx_ptr, plen, 0)
        if hit < 0 { return false }
        sp = hit
    } else if re.inner_lit.len() > 0 {
        let ilen = re.inner_lit.len()
        let lit_ptr = __mem.load_i64(__mem.ptr_of(re.inner_lit), 0)
        let hit = find_lit_raw(src_ptr, n, lit_ptr, ilen, re.inner_min_off)
        if hit < 0 { return false }
        var back = hit
        let bbm = re.before_bm
        while back > 0 && bm4_has(bbm, __mem.load_u8(src_ptr, back - 1)) {
            back -= 1
        }
        sp = back
    }

    var visited = Vec.zeroed(m)
    var curr = Vec.with_capacity(m)
    var next = Vec.with_capacity(m)
    var stk = Vec.with_capacity(m)
    var gen: i64 = 1

    if nfa_add_eps_raw(prog, src_ptr, n, sp, 0, gen, mut visited, mut curr, mut stk) {
        return true
    }

    while true {
        if sp >= n { return false }
        let ch = __mem.load_u8(src_ptr, sp)
        gen += 1
        next.clear()
        let clen = curr.len()
        var ti: i64 = 0
        while ti < clen {
            let pc = curr[ti]
            if inst_matches_byte(prog[pc], classes, ch) {
                if nfa_add_eps_raw(prog, src_ptr, n, sp + 1, pc + 1, gen, mut visited, mut next, mut stk) {
                    return true
                }
            }
            ti += 1
        }
        sp += 1

        curr.clear()
        var ni: i64 = 0
        while ni < next.len() { curr.push(next[ni]); ni += 1 }

        if re.anchored == 0 {
            if curr.len() == 0 && plen > 0 {
                let hit = find_lit_raw(src_ptr, n, pfx_ptr, plen, sp)
                if hit < 0 { return false }
                sp = hit
                gen += 1
            }
            if nfa_add_eps_raw(prog, src_ptr, n, sp, 0, gen, mut visited, mut curr, mut stk) {
                return true
            }
        } else if curr.len() == 0 {
            return false
        }
    }
    false
}

// ---------------------------------------------------------------------------
// Reusable PikeVM Workspace & Capture Engine (Guaranteed O(N*M))
// ---------------------------------------------------------------------------

struct PikeWork {
    visited: Vec,
    curr_pc: Vec,
    next_pc: Vec,
    curr_slots: Vec,
    next_slots: Vec,
    tmp_slots: Vec,
    act_stk: Vec,
    undo_stk: Vec,
    gen: i64,
    inited: i64,
}

impl PikeWork {
    fn __drop(mut self) {
        __rt.vec_free(self.visited)
        __rt.vec_free(self.curr_pc)
        __rt.vec_free(self.next_pc)
        __rt.vec_free(self.curr_slots)
        __rt.vec_free(self.next_slots)
        __rt.vec_free(self.tmp_slots)
        __rt.vec_free(self.act_stk)
        __rt.vec_free(self.undo_stk)
    }
}

fn pike_work_empty() -> PikeWork {
    PikeWork {
        visited: Vec.new(),
        curr_pc: Vec.new(),
        next_pc: Vec.new(),
        curr_slots: Vec.new(),
        next_slots: Vec.new(),
        tmp_slots: Vec.new(),
        act_stk: Vec.new(),
        undo_stk: Vec.new(),
        gen: 1,
        inited: 0,
    }
}

fn pike_work_ensure(mut ws: PikeWork, m: i64, nslots: i64) {
    if ws.inited != 0 { return }
    var vis = ws.visited
    var i: i64 = 0
    while i < m { vis.push(0); i += 1 }
    var ts = ws.tmp_slots
    i = 0
    while i < nslots { ts.push(-1); i += 1 }
    ws.inited = 1
}

fn pike_add_thread_raw(
    prog: Vec,
    src_ptr: i64,
    n: i64,
    sp: i64,
    start_pc: i64,
    nslots: i64,
    gen: i64,
    mut cur_slots: Vec,
    mut visited: Vec,
    mut dst_pc: Vec,
    mut dst_slots: Vec,
    mut act_stk: Vec,
    mut undo_stk: Vec
) {
    act_stk.clear()
    undo_stk.clear()
    act_stk.push(start_pc)
    while act_stk.len() > 0 {
        let act = act_stk.pop()
        if act < 0 {
            let sl = -1 - act
            cur_slots[sl] = undo_stk.pop()
            continue
        }
        let pc = act
        if visited[pc] == gen { continue }
        visited[pc] = gen
        let w = prog[pc]
        let op = inst_op(w)
        if op == OP_JMP {
            act_stk.push(inst_a1(w))
        } else if op == OP_SPLIT {
            act_stk.push(inst_a2(w))
            act_stk.push(inst_a1(w))
        } else if op == OP_SAVE {
            let sl = inst_a1(w)
            if sl < nslots {
                act_stk.push(-1 - sl)
                undo_stk.push(cur_slots[sl])
                cur_slots[sl] = sp
            }
            act_stk.push(pc + 1)
        } else if op >= OP_ASSERT_BOL && op <= OP_ASSERT_NONWORD {
            if assert_holds_raw(op, inst_a1(w), src_ptr, n, sp) {
                act_stk.push(pc + 1)
            }
        } else {
            dst_pc.push(pc)
            var s: i64 = 0
            while s < nslots {
                dst_slots.push(cur_slots[s])
                s += 1
            }
        }
    }
}

@hot
fn pikevm_find_raw(
    re: PureRegex,
    src_ptr: i64,
    n: i64,
    search_from: i64,
    want_all_groups: bool,
    mut best_slots: Vec,
    mut ws: PikeWork
) -> bool {
    let prog = re.prog
    let classes = re.classes
    let m = prog.len()
    if search_from < 0 || search_from > n { return false }

    let plen = re.prefix.len()
    let pfx_ptr = if plen > 0 { __mem.load_i64(__mem.ptr_of(re.prefix), 0) } else { 0 }
    var sp = search_from
    if re.anchored != 0 {
        if sp > 0 { return false }
        if plen > 0 {
            if plen > n || rt_memcmp(src_ptr, pfx_ptr, plen) != 0 { return false }
        }
    } else if plen > 0 {
        let hit = find_lit_raw(src_ptr, n, pfx_ptr, plen, sp)
        if hit < 0 { return false }
        sp = hit
    } else if re.inner_lit.len() > 0 {
        let ilen = re.inner_lit.len()
        let lit_ptr = __mem.load_i64(__mem.ptr_of(re.inner_lit), 0)
        let hit = find_lit_raw(src_ptr, n, lit_ptr, ilen, sp + re.inner_min_off)
        if hit < 0 { return false }
        var back = hit
        let bbm = re.before_bm
        while back > sp && bm4_has(bbm, __mem.load_u8(src_ptr, back - 1)) {
            back -= 1
        }
        sp = back
    }

    let nslots = if want_all_groups { (re.num_groups + 1) * 2 } else { 2 }
    if best_slots.len() != nslots {
        best_slots.clear()
        var ii: i64 = 0
        while ii < nslots { best_slots.push(-1); ii += 1 }
    } else {
        var ii: i64 = 0
        while ii < nslots { best_slots[ii] = -1; ii += 1 }
    }

    pike_work_ensure(mut ws, m, nslots)
    var visited = ws.visited
    var curr_pc = ws.curr_pc
    var next_pc = ws.next_pc
    var curr_slots = ws.curr_slots
    var next_slots = ws.next_slots
    var tmp_slots = ws.tmp_slots
    var act_stk = ws.act_stk
    var undo_stk = ws.undo_stk
    curr_pc.clear()
    curr_slots.clear()
    var ii: i64 = 0
    while ii < nslots { tmp_slots[ii] = -1; ii += 1 }

    ws.gen += 1
    var gen = ws.gen
    var found = false
    pike_add_thread_raw(
        prog, src_ptr, n, sp, 0, nslots, gen,
        mut tmp_slots, mut visited, mut curr_pc, mut curr_slots, mut act_stk, mut undo_stk
    )

    while true {
        gen += 1
        next_pc.clear()
        next_slots.clear()
        let clen = curr_pc.len()
        var ti: i64 = 0
        while ti < clen {
            let pc = curr_pc[ti]
            let w = prog[pc]
            let op = inst_op(w)
            let base = ti * nslots
            if op == OP_MATCH {
                var s: i64 = 0
                while s < nslots {
                    best_slots[s] = curr_slots[base + s]
                    s += 1
                }
                found = true
                break
            }
            if sp < n && inst_matches_byte(w, classes, __mem.load_u8(src_ptr, sp)) {
                var s: i64 = 0
                while s < nslots {
                    tmp_slots[s] = curr_slots[base + s]
                    s += 1
                }
                pike_add_thread_raw(
                    prog, src_ptr, n, sp + 1, pc + 1, nslots, gen,
                    mut tmp_slots, mut visited, mut next_pc, mut next_slots, mut act_stk, mut undo_stk
                )
            }
            ti += 1
        }

        if sp >= n { break }
        sp += 1

        curr_pc.clear()
        var k: i64 = 0
        while k < next_pc.len() { curr_pc.push(next_pc[k]); k += 1 }
        curr_slots.clear()
        k = 0
        while k < next_slots.len() { curr_slots.push(next_slots[k]); k += 1 }

        if !found && re.anchored == 0 {
            if curr_pc.len() == 0 {
                if plen > 0 {
                    let hit = find_lit_raw(src_ptr, n, pfx_ptr, plen, sp)
                    if hit < 0 { break }
                    sp = hit
                    gen += 1
                } else if re.inner_lit.len() > 0 {
                    let ilen = re.inner_lit.len()
                    let ilit_ptr = __mem.load_i64(__mem.ptr_of(re.inner_lit), 0)
                    let hit = find_lit_raw(src_ptr, n, ilit_ptr, ilen, sp + re.inner_min_off)
                    if hit < 0 { break }
                    var back = hit
                    let bbm = re.before_bm
                    while back > sp && bm4_has(bbm, __mem.load_u8(src_ptr, back - 1)) {
                        back -= 1
                    }
                    sp = back
                    gen += 1
                }
            }
            var s: i64 = 0
            while s < nslots { tmp_slots[s] = -1; s += 1 }
            pike_add_thread_raw(
                prog, src_ptr, n, sp, 0, nslots, gen,
                mut tmp_slots, mut visited, mut curr_pc, mut curr_slots, mut act_stk, mut undo_stk
            )
        } else if curr_pc.len() == 0 {
            break
        }
    }
    ws.gen = gen
    found
}

@hot
fn fast_find_raw(
    re: PureRegex,
    src_ptr: i64,
    n: i64,
    search_from: i64,
    want_all_groups: bool,
    mut slots: Vec,
    mut ws: PikeWork
) -> bool {
    if search_from < 0 || search_from > n { return false }
    let nslots = if want_all_groups { (re.num_groups + 1) * 2 } else { 2 }
    if slots.len() != nslots {
        slots.clear()
        var ii: i64 = 0
        while ii < nslots { slots.push(-1); ii += 1 }
    } else {
        var ii: i64 = 0
        while ii < nslots { slots[ii] = -1; ii += 1 }
    }

    let plen = re.prefix.len()
    if re.anchored != 0 {
        if search_from > 0 { return false }
        if plen > 0 {
            let pfx_ptr = __mem.load_i64(__mem.ptr_of(re.prefix), 0)
            if plen > n || rt_memcmp(src_ptr, pfx_ptr, plen) != 0 { return false }
        }
        return fast_match_at_slots(re, src_ptr, n, 0, nslots, mut slots)
    }
    if plen > 0 {
        let pfx_ptr = __mem.load_i64(__mem.ptr_of(re.prefix), 0)
        var pos = search_from
        while pos <= n - plen {
            let hit = find_lit_raw(src_ptr, n, pfx_ptr, plen, pos)
            if hit < 0 { return false }
            if fast_match_at_slots(re, src_ptr, n, hit, nslots, mut slots) { return true }
            pos = hit + 1
        }
        return false
    }
    let ilen = re.inner_lit.len()
    if ilen > 0 {
        let lit_ptr = __mem.load_i64(__mem.ptr_of(re.inner_lit), 0)
        let bbm = re.before_bm
        let w0 = bbm[0]; let w1 = bbm[1]; let w2 = bbm[2]; let w3 = bbm[3]
        let has_sbm = re.has_start_bm != 0
        let sbm = re.start_bm
        let sw0 = sbm[0]; let sw1 = sbm[1]; let sw2 = sbm[2]; let sw3 = sbm[3]
        var lit_pos = search_from + re.inner_min_off
        while lit_pos <= n - ilen {
            let hit = find_lit_raw(src_ptr, n, lit_ptr, ilen, lit_pos)
            if hit < 0 { return false }
            var back = hit
            while back > search_from {
                let b = __mem.load_u8(src_ptr, back - 1)
                let wi = bits.lshr(b, 6)
                let word = if wi == 0 { w0 } else if wi == 1 { w1 } else if wi == 2 { w2 } else { w3 }
                if (bits.lshr(word, b & 63) & 1) == 0 { break }
                back -= 1
            }
            if hit - back > 256 {
                return pikevm_find_raw(re, src_ptr, n, back, want_all_groups, mut slots, mut ws)
            }
            var cand = back
            let cend = hit - re.inner_min_off
            while cand <= cend {
                var ok_start = true
                if has_sbm {
                    let cb = __mem.load_u8(src_ptr, cand)
                    let cwi = bits.lshr(cb, 6)
                    let sword = if cwi == 0 { sw0 } else if cwi == 1 { sw1 } else if cwi == 2 { sw2 } else { sw3 }
                    ok_start = (bits.lshr(sword, cb & 63) & 1) != 0
                }
                if ok_start && fast_match_at_slots(re, src_ptr, n, cand, nslots, mut slots) { return true }
                cand += 1
            }
            lit_pos = hit + 1
        }
        return false
    }
    if re.has_start_bm != 0 {
        let sbm = re.start_bm
        let w0 = sbm[0]; let w1 = sbm[1]; let w2 = sbm[2]; let w3 = sbm[3]
        var sp = search_from
        var tries: i64 = 0
        while sp < n {
            let b = __mem.load_u8(src_ptr, sp)
            let wi = bits.lshr(b, 6)
            let word = if wi == 0 { w0 } else if wi == 1 { w1 } else if wi == 2 { w2 } else { w3 }
            if (bits.lshr(word, b & 63) & 1) != 0 {
                if fast_match_at_slots(re, src_ptr, n, sp, nslots, mut slots) { return true }
                tries += 1
                if tries > 16 {
                    return pikevm_find_raw(re, src_ptr, n, sp + 1, want_all_groups, mut slots, mut ws)
                }
            }
            sp += 1
        }
        return false
    }
    pikevm_find_raw(re, src_ptr, n, search_from, want_all_groups, mut slots, mut ws)
}

@inline
fn re_exec_find(
    re: PureRegex,
    src_ptr: i64,
    n: i64,
    search_from: i64,
    want_all_groups: bool,
    mut slots: Vec,
    mut ws: PikeWork
) -> bool {
    if re.fast_ok != 0 {
        return fast_find_raw(re, src_ptr, n, search_from, want_all_groups, mut slots, mut ws)
    }
    pikevm_find_raw(re, src_ptr, n, search_from, want_all_groups, mut slots, mut ws)
}

// ---------------------------------------------------------------------------
// Replacement Template Expander (`$0`, `$1`..`$9`, `${N}`, `$$`)
// ---------------------------------------------------------------------------

fn expand_replacement_raw(
    mut sb: StringBuilder,
    repl: str,
    src_ptr: i64,
    slots: Vec,
    num_groups: i64
) {
    let rlen = str.len(repl)
    let repl_ptr = __mem.ptr_of(repl)
    let sb_ptr = __mem.ptr_of(sb)
    var i: i64 = 0
    var run_start: i64 = 0
    while i < rlen {
        if __mem.load_u8(repl_ptr, i) != 36 { // not `$`
            i += 1
            continue
        }
        if i > run_start {
            rt_sb_push_mem(sb_ptr, repl_ptr + run_start, i - run_start)
        }
        if i + 1 >= rlen {
            sb.push_byte(36)
            i += 1
            run_start = i
            break
        }
        let nx = __mem.load_u8(repl_ptr, i + 1)
        if nx == 36 { // `$$` -> literal `$`
            sb.push_byte(36)
            i += 2
            run_start = i
            continue
        }
        if nx == 123 { // `${N}`
            var q = i + 2
            var gid: i64 = 0
            var digits: i64 = 0
            while q < rlen {
                let qb = __mem.load_u8(repl_ptr, q)
                if qb < 48 || qb > 57 { break }
                if gid < 100000 { gid = gid * 10 + (qb - 48) }
                digits += 1
                q += 1
            }
            if digits > 0 && q < rlen && __mem.load_u8(repl_ptr, q) == 125 {
                if gid >= 0 && gid <= num_groups {
                    let gs = slots[gid * 2]
                    let ge = slots[gid * 2 + 1]
                    if gs >= 0 && ge >= gs {
                        rt_sb_push_mem(sb_ptr, src_ptr + gs, ge - gs)
                    }
                }
                i = q + 1
                run_start = i
                continue
            }
            sb.push_byte(36)
            i += 1
            run_start = i
            continue
        }
        if nx >= 48 && nx <= 57 { // `$0`..`$9` (or 2-digit if group exists)
            var gid = nx - 48
            var adv: i64 = 2
            if gid > 0 && i + 2 < rlen {
                let b2 = __mem.load_u8(repl_ptr, i + 2)
                if b2 >= 48 && b2 <= 57 {
                    let g2 = gid * 10 + (b2 - 48)
                    if g2 <= num_groups {
                        gid = g2
                        adv = 3
                    }
                }
            }
            if gid >= 0 && gid <= num_groups {
                let gs = slots[gid * 2]
                let ge = slots[gid * 2 + 1]
                if gs >= 0 && ge >= gs {
                    rt_sb_push_mem(sb_ptr, src_ptr + gs, ge - gs)
                }
            }
            i += adv
            run_start = i
            continue
        }
        sb.push_byte(36)
        i += 1
        run_start = i
    }
    if rlen > run_start {
        rt_sb_push_mem(sb_ptr, repl_ptr + run_start, rlen - run_start)
    }
}

// ---------------------------------------------------------------------------
// Public `RegexMatch` Struct (Single-Pass Captures)
// ---------------------------------------------------------------------------

/// Result of `PureRegex.captures(s)` holding full match and all capture groups (RAII-freed).
pub struct RegexMatch {
    src: Bytes,
    slots: Vec,
    num_groups: i64,
    ok: i64,
}

impl RegexMatch {
    pub fn __drop(mut self) {
        __rt.bytes_free(self.src)
        __rt.vec_free(self.slots)
    }

    /// Returns `true` if the regex matched.
    pub fn matched(self) -> bool { self.ok != 0 }

    /// Returns 0-based start byte offset of full match, or `-1` if no match.
    pub fn start(self) -> i64 {
        if self.ok == 0 || self.slots.len() < 2 { return -1 }
        self.slots[0]
    }

    /// Returns exclusive end byte offset of full match, or `-1` if no match.
    pub fn end(self) -> i64 {
        if self.ok == 0 || self.slots.len() < 2 { return -1 }
        self.slots[1]
    }

    /// Returns number of parenthesized capture groups in the pattern (excluding group 0).
    pub fn group_count(self) -> i64 { self.num_groups }

    /// Returns 0-based start byte offset of capture group `idx` (`0` = full match), or `-1`.
    pub fn group_start(self, idx: i64) -> i64 {
        if self.ok == 0 || idx < 0 || idx > self.num_groups { return -1 }
        let k = idx * 2
        if k + 1 >= self.slots.len() { return -1 }
        self.slots[k]
    }

    /// Returns exclusive end byte offset of capture group `idx` (`0` = full match), or `-1`.
    pub fn group_end(self, idx: i64) -> i64 {
        if self.ok == 0 || idx < 0 || idx > self.num_groups { return -1 }
        let k = idx * 2
        if k + 1 >= self.slots.len() { return -1 }
        self.slots[k + 1]
    }

    /// Returns captured substring for group `idx` (`0` = full match, `1..N` = groups), or `""`.
    pub fn group(self, idx: i64) -> str {
        let gs = self.group_start(idx)
        let ge = self.group_end(idx)
        if gs < 0 || ge < gs { return str.slice("", 0, 0) }
        self.src.slice_str(gs, ge - gs)
    }
}

// ---------------------------------------------------------------------------
// Public `PureRegex` Struct & Implementation
// ---------------------------------------------------------------------------

/// Compiled linear-time Thompson NFA / PikeVM regular expression (RAII-freed at scope exit).
pub struct PureRegex {
    prog: Vec,
    classes: Vec,
    prefix: Bytes,
    inner_lit: Bytes,
    before_bm: Vec,
    start_bm: Vec,
    fast_ops: Vec,
    fast_lits: Bytes,
    inner_min_off: i64,
    has_start_bm: i64,
    fast_ok: i64,
    num_groups: i64,
    anchored: i64,
    valid: i64,
    err_code: i64,
    err_off: i64,
}

fn re_find_first(re: PureRegex, s: str) -> str {
    if re.valid == 0 { return str.slice("", 0, 0) }
    let src_ptr = __mem.ptr_of(s)
    let n = str.len(s)
    var slots = Vec.with_capacity(2)
    var ws = pike_work_empty()
    if !re_exec_find(re, src_ptr, n, 0, false, mut slots, mut ws) { return str.slice("", 0, 0) }
    if slots[0] < 0 || slots[1] < slots[0] { return str.slice("", 0, 0) }
    raw_slice_str(src_ptr, slots[0], slots[1] - slots[0])
}

impl PureRegex {
    /// Compiles regular expression `pattern` into a linear-time PikeVM bytecode program.
    pub fn compile(pattern: str) -> PureRegex {
        let plen = str.len(pattern)
        var re = PureRegex {
            prog: Vec.with_capacity(plen * 2 + 8),
            classes: Vec.new(),
            prefix: Bytes.new(),
            inner_lit: Bytes.new(),
            before_bm: Vec.zeroed(4),
            start_bm: Vec.zeroed(4),
            fast_ops: Vec.new(),
            fast_lits: Bytes.new(),
            inner_min_off: 0,
            has_start_bm: 0,
            fast_ok: 0,
            num_groups: 0,
            anchored: 0,
            valid: 0,
            err_code: RE_OK,
            err_off: -1,
        }
        var p = ReParser {
            pat: Bytes.from_str(pattern),
            pos: 0,
            plen: plen,
            flags: 0,
            depth: 0,
            num_groups: 0,
            err_code: RE_OK,
            err_off: -1,
            ast_kind: Vec.with_capacity(plen + 8),
            ast_a0: Vec.with_capacity(plen + 8),
            ast_a1: Vec.with_capacity(plen + 8),
            ast_ch: Vec.with_capacity(plen + 8),
        }

        var classes = re.classes
        let root = parse_alt(mut p, mut classes)
        if root < 0 {
            re.err_code = p.err_code
            re.err_off = p.err_off
            return re
        }
        if p.pos < p.plen {
            re.err_code = RE_UNMATCHED_RPAREN
            re.err_off = p.pos
            return re
        }

        re.num_groups = p.num_groups
        if ast_is_start_anchored(p, root) { re.anchored = 1 }
        var pfx = re.prefix
        let _ = ast_extract_prefix(p, root, mut pfx)

        if re.anchored == 0 && pfx.len() == 0 {
            var ilit = re.inner_lit
            var bbm = re.before_bm
            let min_off = ast_extract_inner_lit(p, classes, root, mut ilit, mut bbm)
            if min_off >= 0 && ilit.len() > 0 {
                re.inner_min_off = min_off
            }
            var sbm = re.start_bm
            if ast_first_bytes(p, classes, root, mut sbm) {
                re.has_start_bm = 1
            }
        }

        var fops = re.fast_ops
        var flits = re.fast_lits
        if compile_fast_ops(p, classes, root, mut fops, mut flits) {
            re.fast_ok = 1
        }

        var prog = re.prog
        prog.push(pack_inst(OP_SAVE, 0, 0))
        if !compile_ast(p, root, mut prog) {
            re.err_code = RE_PROG_TOO_LARGE
            re.err_off = 0
            return re
        }
        prog.push(pack_inst(OP_SAVE, 1, 0))
        prog.push(pack_inst(OP_MATCH, 0, 0))
        re.valid = 1
        re
    }

    pub fn __drop(mut self) {
        __rt.vec_free(self.prog)
        __rt.vec_free(self.classes)
        __rt.bytes_free(self.prefix)
        __rt.bytes_free(self.inner_lit)
        __rt.vec_free(self.before_bm)
        __rt.vec_free(self.start_bm)
        __rt.vec_free(self.fast_ops)
        __rt.bytes_free(self.fast_lits)
    }

    /// Returns `true` if the pattern compiled cleanly with valid syntax.
    pub fn is_valid(self) -> bool { self.valid != 0 }

    /// Returns a descriptive compile error message, or `""` if valid.
    pub fn error_msg(self) -> str {
        let c = self.err_code
        if c == RE_OK { return "" }
        if c == RE_UNMATCHED_LPAREN { return "unclosed capturing or non-capturing group '('" }
        if c == RE_UNMATCHED_RPAREN { return "unmatched closing parenthesis ')'" }
        if c == RE_UNCLOSED_CLASS { return "unclosed character class '['" }
        if c == RE_INVALID_RANGE { return "invalid character class range (start > end or shorthand endpoint)" }
        if c == RE_TRAILING_ESCAPE { return "trailing backslash '\\' at end of pattern" }
        if c == RE_INVALID_HEX { return "invalid \\xHH hexadecimal escape sequence" }
        if c == RE_BAD_QUANTIFIER { return "quantifier has nothing to repeat or follows another quantifier" }
        if c == RE_BAD_REPEAT { return "invalid repetition count {m,n} (min > max or exceeds limit 1000)" }
        if c == RE_INVALID_GROUP { return "invalid inline group or flag modifier '(?...)'" }
        if c == RE_INVALID_POSIX { return "unknown POSIX character class '[:...:]'" }
        if c == RE_MAX_DEPTH { return "maximum group nesting depth (128) exceeded" }
        if c == RE_PROG_TOO_LARGE { return "compiled regex bytecode exceeds size limit" }
        "regex compile error"
    }

    /// Returns the number of parenthesized capture groups in the pattern (unlimited).
    pub fn group_count(self) -> i64 {
        if self.valid == 0 { return 0 }
        self.num_groups
    }

    /// Returns `true` if the regex matches anywhere inside `s` (O(N*M) guaranteed).
    pub fn is_match(self, s: str) -> bool {
        if self.valid == 0 { return false }
        let src_ptr = __mem.ptr_of(s)
        let n = str.len(s)
        if self.fast_ok != 0 {
            return fast_is_match_raw(self, src_ptr, n)
        }
        nfa_is_match_raw(self, src_ptr, n)
    }

    /// Returns the first matched substring in `s`, or `""` if no match.
    pub fn find(self, s: str) -> str {
        re_find_first(self, s)
    }

    /// Returns the 0-based start byte offset of the first match in `s`, or `-1`.
    pub fn find_start(self, s: str) -> i64 {
        if self.valid == 0 { return -1 }
        let src_ptr = __mem.ptr_of(s)
        let n = str.len(s)
        var slots = Vec.with_capacity(2)
        var ws = pike_work_empty()
        if !re_exec_find(self, src_ptr, n, 0, false, mut slots, mut ws) { return -1 }
        slots[0]
    }

    /// Returns the exclusive end byte offset of the first match in `s`, or `-1`.
    pub fn find_end(self, s: str) -> i64 {
        if self.valid == 0 { return -1 }
        let src_ptr = __mem.ptr_of(s)
        let n = str.len(s)
        var slots = Vec.with_capacity(2)
        var ws = pike_work_empty()
        if !re_exec_find(self, src_ptr, n, 0, false, mut slots, mut ws) { return -1 }
        slots[1]
    }

    /// Executes a single-pass match returning a `RegexMatch` with all capture groups.
    pub fn captures(self, s: str) -> RegexMatch {
        var rm = RegexMatch {
            src: Bytes.new(),
            slots: Vec.with_capacity((self.num_groups + 1) * 2),
            num_groups: self.num_groups,
            ok: 0,
        }
        if self.valid == 0 { return rm }
        let src_ptr = __mem.ptr_of(s)
        let n = str.len(s)
        var slots = rm.slots
        var ws = pike_work_empty()
        if re_exec_find(self, src_ptr, n, 0, true, mut slots, mut ws) {
            rm.ok = 1
            var dst_src = rm.src
            dst_src.push_str(s)
        }
        rm
    }

    /// Returns capture group `idx` (`0` = full match, `1..N` = groups) from the first match.
    pub fn group(self, s: str, idx: i64) -> str {
        if self.valid == 0 || idx < 0 || idx > self.num_groups { return str.slice("", 0, 0) }
        let src_ptr = __mem.ptr_of(s)
        let n = str.len(s)
        var slots = Vec.with_capacity((self.num_groups + 1) * 2)
        var ws = pike_work_empty()
        if !re_exec_find(self, src_ptr, n, 0, true, mut slots, mut ws) { return str.slice("", 0, 0) }
        let gs = slots[idx * 2]
        let ge = slots[idx * 2 + 1]
        if gs < 0 || ge < gs { return str.slice("", 0, 0) }
        raw_slice_str(src_ptr, gs, ge - gs)
    }

    /// Single-pass capture extraction returning `[g0, g1, ..., gN]` as a `StrVec`, or empty if no match.
    pub fn groups(self, s: str) -> StrVec {
        var out = StrVec.new()
        if self.valid == 0 { return out }
        let src_ptr = __mem.ptr_of(s)
        let n = str.len(s)
        let ng = self.num_groups
        var slots = Vec.with_capacity((ng + 1) * 2)
        var ws = pike_work_empty()
        if !re_exec_find(self, src_ptr, n, 0, true, mut slots, mut ws) { return out }
        var gi: i64 = 0
        while gi <= ng {
            let gs = slots[gi * 2]
            let ge = slots[gi * 2 + 1]
            if gs >= 0 && ge >= gs {
                out.push(raw_slice_str(src_ptr, gs, ge - gs))
            } else {
                out.push("")
            }
            gi += 1
        }
        out
    }

    /// Returns all non-overlapping matched substrings in `s` as a `StrVec`.
    pub fn find_all(self, s: str) -> StrVec {
        var out = StrVec.new()
        if self.valid == 0 { return out }
        let src_ptr = __mem.ptr_of(s)
        let n = str.len(s)
        var slots = Vec.with_capacity(2)
        var ws = pike_work_empty()
        var pos: i64 = 0
        while pos <= n {
            if !re_exec_find(self, src_ptr, n, pos, false, mut slots, mut ws) { break }
            let ms = slots[0]
            let me = slots[1]
            if ms < 0 || me < ms { break }
            out.push(raw_slice_str(src_ptr, ms, me - ms))
            if me > ms {
                pos = me
            } else {
                if me >= n { break }
                pos = me + 1
            }
        }
        out
    }

    /// Returns 0-based start byte offsets of all non-overlapping matches in `s`.
    pub fn find_all_starts(self, s: str) -> Vec[i64] {
        var out = Vec[i64].new()
        if self.valid == 0 { return out }
        let src_ptr = __mem.ptr_of(s)
        let n = str.len(s)
        var slots = Vec.with_capacity(2)
        var ws = pike_work_empty()
        var pos: i64 = 0
        while pos <= n {
            if !re_exec_find(self, src_ptr, n, pos, false, mut slots, mut ws) { break }
            let ms = slots[0]
            let me = slots[1]
            if ms < 0 || me < ms { break }
            out.push(ms)
            if me > ms {
                pos = me
            } else {
                if me >= n { break }
                pos = me + 1
            }
        }
        out
    }

    /// Returns exclusive end byte offsets of all non-overlapping matches in `s`.
    pub fn find_all_ends(self, s: str) -> Vec[i64] {
        var out = Vec[i64].new()
        if self.valid == 0 { return out }
        let src_ptr = __mem.ptr_of(s)
        let n = str.len(s)
        var slots = Vec.with_capacity(2)
        var ws = pike_work_empty()
        var pos: i64 = 0
        while pos <= n {
            if !re_exec_find(self, src_ptr, n, pos, false, mut slots, mut ws) { break }
            let ms = slots[0]
            let me = slots[1]
            if ms < 0 || me < ms { break }
            out.push(me)
            if me > ms {
                pos = me
            } else {
                if me >= n { break }
                pos = me + 1
            }
        }
        out
    }

    /// Replaces every non-overlapping match in `s` with `repl` (supports `$0`, `$1`..`$9`, `${N}`, `$$`).
    pub fn replace_all(self, s: str, repl: str) -> str {
        if self.valid == 0 { return str.slice(s, 0, str.len(s)) }
        let src_ptr = __mem.ptr_of(s)
        let n = str.len(s)
        let need_groups = str.find(repl, "$") >= 0
        let rlen = str.len(repl)
        var slots = Vec.with_capacity(if need_groups { (self.num_groups + 1) * 2 } else { 2 })
        var ws = pike_work_empty()
        var sb = StringBuilder.with_capacity(n + 32)
        let sb_ptr = __mem.ptr_of(sb)
        let repl_ptr = __mem.ptr_of(repl)
        var pos: i64 = 0
        while pos <= n {
            if !re_exec_find(self, src_ptr, n, pos, need_groups, mut slots, mut ws) {
                if pos < n { rt_sb_push_mem(sb_ptr, src_ptr + pos, n - pos) }
                break
            }
            let ms = slots[0]
            let me = slots[1]
            if ms < 0 || me < ms {
                if pos < n { rt_sb_push_mem(sb_ptr, src_ptr + pos, n - pos) }
                break
            }
            if ms > pos {
                rt_sb_push_mem(sb_ptr, src_ptr + pos, ms - pos)
            }
            if need_groups {
                expand_replacement_raw(mut sb, repl, src_ptr, slots, self.num_groups)
            } else if rlen > 0 {
                rt_sb_push_mem(sb_ptr, repl_ptr, rlen)
            }
            if me > ms {
                pos = me
            } else {
                if me >= n { break }
                sb.push_byte(__mem.load_u8(src_ptr, me))
                pos = me + 1
            }
        }
        sb.finish()
    }

    /// Splits `s` by every non-overlapping match of this regex into a `StrVec`.
    pub fn split(self, s: str) -> StrVec {
        var out = StrVec.new()
        if self.valid == 0 {
            out.push(s)
            return out
        }
        let src_ptr = __mem.ptr_of(s)
        let n = str.len(s)
        var slots = Vec.with_capacity(2)
        var ws = pike_work_empty()
        var last_emit: i64 = 0
        var search_pos: i64 = 0
        while search_pos <= n {
            if !re_exec_find(self, src_ptr, n, search_pos, false, mut slots, mut ws) {
                out.push(raw_slice_str(src_ptr, last_emit, n - last_emit))
                return out
            }
            let ms = slots[0]
            let me = slots[1]
            if ms < 0 || me < ms {
                out.push(raw_slice_str(src_ptr, last_emit, n - last_emit))
                return out
            }
            out.push(raw_slice_str(src_ptr, last_emit, ms - last_emit))
            last_emit = me
            if me > ms {
                search_pos = me
            } else {
                if me >= n {
                    out.push("")
                    return out
                }
                search_pos = me + 1
            }
        }
        out.push(raw_slice_str(src_ptr, last_emit, n - last_emit))
        out
    }
}

// ---------------------------------------------------------------------------
// Top-Level Convenience Functions
// ---------------------------------------------------------------------------

/// Compiles regular expression `pattern` (shorthand for `PureRegex.compile(pattern)`).
pub fn compile(pattern: str) -> PureRegex {
    PureRegex.compile(pattern)
}

/// One-shot check: returns `true` if `pattern` matches anywhere in `s`.
pub fn is_match(pattern: str, s: str) -> bool {
    let re = PureRegex.compile(pattern)
    re.is_match(s)
}

/// One-shot search: returns first substring matching `pattern` in `s`, or `""`.
pub fn find(pattern: str, s: str) -> str {
    let re = PureRegex.compile(pattern)
    re_find_first(re, s)
}

/// One-shot replacement: replaces all non-overlapping matches of `pattern` in `s` with `repl`.
pub fn replace_all(pattern: str, s: str, repl: str) -> str {
    let re = PureRegex.compile(pattern)
    re.replace_all(s, repl)
}

/// One-shot split: splits `s` on every non-overlapping match of `pattern`.
pub fn split(pattern: str, s: str) -> StrVec {
    let re = PureRegex.compile(pattern)
    re.split(s)
}
