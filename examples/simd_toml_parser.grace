// examples/simd_toml_parser.grace — 100% Pure-Grace Zero-Copy SIMD TOML Parser
//
// Proves Grace's Zero-Ceiling Systems Core:
//   - 16-byte flat C-ABI DOM nodes (`sizeof(CfgNode) == 16`, 4 nodes per 64B cache line)
//   - Unboxed contiguous `Vec[CfgNode]` arena (zero per-node malloc, zero string duplication)
//   - Portable hardware SIMD (`u8x32` -> AVX2 on x86-64, NEON on ARM64) for string/comment scanning
//   - DBM-elided bounds checks on SIMD loads and hot byte loops
//   - Branch hints (`std.hint.likely`/`unlikely`) and `@inline`/`@hot`/`@cold` attributes
//   - ZERO `std.toml` calls, ZERO custom C code — 100% user-written Grace!

use std.fs
use std.str
use std.sys
use std.time
use std.hint
use std.simd.{u8x32}

// ---------------------------------------------------------------------------
// 16-Byte Flat DOM Node Layout (4 nodes per 64-byte CPU cache line)
// ---------------------------------------------------------------------------
// meta (u64):
//   bits  0..27 : key_off  (28 bits, up to 256 MiB source)
//   bits 28..35 : key_len  (8 bits, 0..255 bytes direct zero-copy slice in src)
//   bits 36..63 : next     (28 bits, intrusive sibling index, 0 = none)
//
// val (u64):
//   bits 60..63 : kind (KIND_*)
//   TABLE / ARRAY:
//     bits  0..27 : first_child
//     bits 28..55 : last_child
//     bits 56..59 : flags (FLAG_AOT, FLAG_EXPLICIT, FLAG_INLINE)
//   STR / STR_ESC / DATETIME:
//     bits  0..27 : str_off
//     bits 28..55 : str_len
//   INT:
//     bit  59     : 0 = inline 59-bit signed int; 1 = index into `nums` pool
//     bits  0..58 : inline signed value or pool index
//   FLOAT:
//     bits  0..27 : index into `nums` pool (raw IEEE-754 f64 bits)
//   BOOL:
//     bit  0      : 0 / 1

struct CfgNode {
    meta: u64,
    val: u64,
}

const KIND_NULL: i64     = 0
const KIND_BOOL: i64     = 1
const KIND_INT: i64      = 2
const KIND_FLOAT: i64    = 3
const KIND_STR: i64      = 4
const KIND_STR_ESC: i64  = 5
const KIND_DATETIME: i64 = 6
const KIND_ARRAY: i64    = 7
const KIND_TABLE: i64    = 8

const FLAG_EXPLICIT: i64 = 1
const FLAG_INLINE: i64   = 2
const FLAG_AOT: i64      = 4

const MASK28: i64        = 0x0FFFFFFF
const META_KEEP_KEY: i64 = 0x0000000FFFFFFFFF
const VAL_KEEP_TOP: i64  = -72057594037927936 // 0xFF00000000000000

// ---------------------------------------------------------------------------
// Bit-Packing Helpers (all @inline -> zero function-call overhead)
// ---------------------------------------------------------------------------
@inline
fn pack_meta(koff: i64, klen: i64, nxt: i64) -> i64 {
    (koff & MASK28) | ((klen & 0xFF) << 28) | ((nxt & MASK28) << 36)
}

@inline
fn node_key_off(meta: i64) -> i64 { meta & MASK28 }

@inline
fn node_key_len(meta: i64) -> i64 { (meta >> 28) & 0xFF }

@inline
fn node_next(meta: i64) -> i64 { (meta >> 36) & MASK28 }

@inline
fn node_kind(val: i64) -> i64 { (val >> 60) & 0xF }

@inline
fn node_first(val: i64) -> i64 { val & MASK28 }

@inline
fn node_last(val: i64) -> i64 { (val >> 28) & MASK28 }

@inline
fn node_flags(val: i64) -> i64 { (val >> 56) & 0xF }

@inline
fn pack_cont(kind: i64, first: i64, last: i64, flags: i64) -> i64 {
    (kind << 60) | ((flags & 0xF) << 56) | ((last & MASK28) << 28) | (first & MASK28)
}

@inline
fn pack_str(kind: i64, soff: i64, slen: i64) -> i64 {
    (kind << 60) | ((slen & MASK28) << 28) | (soff & MASK28)
}

@inline
fn pack_int(v: i64, mut nums: Vec) -> i64 {
    // Fits in signed 59-bit inline payload if top 6 bits are all-0 or all-1
    let top = v >> 58
    if hint.likely(top == 0 || top == -1) {
        return (KIND_INT << 60) | (v & 0x07FFFFFFFFFFFFFF)
    }
    let idx = nums.len()
    nums.push(v)
    (KIND_INT << 60) | (1 << 59) | (idx & MASK28)
}

@inline
fn node_int_val(val: i64, nums: Vec) -> i64 {
    if hint.likely((val & (1 << 59)) == 0) {
        return (val << 5) >> 5
    }
    nums[val & MASK28]
}

@inline
fn node_str_off(val: i64) -> i64 { val & MASK28 }

@inline
fn node_str_len(val: i64) -> i64 { (val >> 28) & MASK28 }

@inline
fn is_bare_key_byte(b: i64) -> bool {
    let lo = b | 32
    (lo >= 97 && lo <= 122) || (b >= 48 && b <= 57) || b == 95 || b == 45
}

// ---------------------------------------------------------------------------
// Portable Hardware SIMD Scanners (`u8x32` -> AVX2 / NEON, DBM bounds-free!)
// ---------------------------------------------------------------------------

// Scan forward to '\n' (10) or '\r' (13) at 32 bytes per iteration
@hot
@inline
fn scan_eol_simd(src: Bytes, start: i64, n: i64) -> i64
    requires start >= 0
{
    let len = src.len()
    let v_lf = u8x32.splat(10)
    let v_cr = u8x32.splat(13)
    var p = start
    while p + 32 <= len {
        let chunk = u8x32.load(src, p)
        let hit = chunk.eq(v_lf) | chunk.eq(v_cr)
        if hit.any() {
            return p + hit.first_set()
        }
        p += 32
    }
    while p < len {
        let b = src[p]
        if b == 10 || b == 13 { return p }
        p += 1
    }
    n
}

// Scan inside basic string `"..."` for `"` (34), `\` (92), or `\n` (10) at 32 bytes/iter
@hot
@inline
fn scan_dq_simd(src: Bytes, start: i64) -> i64
    requires start >= 0
{
    let len = src.len()
    let v_q = u8x32.splat(34)
    let v_bs = u8x32.splat(92)
    let v_lf = u8x32.splat(10)
    var p = start
    while p + 32 <= len {
        let chunk = u8x32.load(src, p)
        let hit = chunk.eq(v_q) | chunk.eq(v_bs) | chunk.eq(v_lf)
        if hit.any() {
            return p + hit.first_set()
        }
        p += 32
    }
    while p < len {
        let b = src[p]
        if b == 34 || b == 92 || b == 10 { return p }
        p += 1
    }
    len
}

// Scan inside literal string `'...'` for `'` (39) or `\n` (10) at 32 bytes/iter
@inline
fn scan_sq_simd(src: Bytes, start: i64) -> i64
    requires start >= 0
{
    let len = src.len()
    let v_sq = u8x32.splat(39)
    let v_lf = u8x32.splat(10)
    var p = start
    while p + 32 <= len {
        let chunk = u8x32.load(src, p)
        let hit = chunk.eq(v_sq) | chunk.eq(v_lf)
        if hit.any() {
            return p + hit.first_set()
        }
        p += 32
    }
    while p < len {
        let b = src[p]
        if b == 39 || b == 10 { return p }
        p += 1
    }
    len
}

// Skip horizontal spaces/tabs
@inline
fn skip_ws(src: Bytes, start: i64, n: i64) -> i64
    requires start >= 0
{
    let len = src.len()
    var p = start
    while p < len {
        let b = src[p]
        if b == 32 || b == 9 { p += 1 } else { break }
    }
    p
}

// Skip whitespace, newlines, and `# ...` comments
@inline
fn skip_ws_nl_comments(src: Bytes, start: i64, n: i64) -> i64
    requires start >= 0
{
    let len = src.len()
    var p = start
    while p < len {
        let b = src[p]
        if b == 32 || b == 9 || b == 10 || b == 13 {
            p += 1
        } else if b == 35 {
            p = scan_eol_simd(src, p + 1, len)
        } else {
            break
        }
    }
    p
}

// ---------------------------------------------------------------------------
// Flat Arena Child Operations (zero malloc, intrusive sibling list in 16B)
// ---------------------------------------------------------------------------
@inline
fn alloc_node(mut nodes: Vec[CfgNode], meta: i64, val: i64) -> i64 {
    let idx = nodes.len()
    nodes.push(CfgNode { meta: meta, val: val })
    idx
}

@inline
fn append_child(mut nodes: Vec[CfgNode], parent: i64, child: i64) {
    let pv = nodes[parent].val
    let last = node_last(pv)
    if last == 0 {
        nodes[parent].val = (pv & VAL_KEEP_TOP) | ((child & MASK28) << 28) | (child & MASK28)
    } else {
        nodes[last].meta = (nodes[last].meta & META_KEEP_KEY) | ((child & MASK28) << 36)
        nodes[parent].val = (pv & (VAL_KEEP_TOP | MASK28)) | ((child & MASK28) << 28)
    }
}

@inline
fn find_child_slice(src: Bytes, nodes: Vec[CfgNode], parent: i64, koff: i64, klen: i64) -> i64 {
    var cur = node_first(nodes[parent].val)
    while cur != 0 {
        let m = nodes[cur].meta
        if node_key_len(m) == klen && src.slice_eq(node_key_off(m), klen, src, koff) {
            return cur
        }
        cur = node_next(m)
    }
    0
}

@inline
fn find_child_str(src: Bytes, nodes: Vec[CfgNode], parent: i64, key: str) -> i64 {
    let klen = str.len(key)
    var cur = node_first(nodes[parent].val)
    while cur != 0 {
        let m = nodes[cur].meta
        if node_key_len(m) == klen && src.slice_eq_str(node_key_off(m), klen, key) {
            return cur
        }
        cur = node_next(m)
    }
    0
}

// ---------------------------------------------------------------------------
// Value Parsers (Strings, Numbers, Bools, Inline Arrays, Inline Tables)
// ---------------------------------------------------------------------------
@cold
fn parse_dq_escaped(src: Bytes, mut p: i64, len: i64) -> i64
    requires p >= 0
{
    while p < len {
        let b = src[p]
        if b == 34 { return p }
        if b == 92 {
            p += 2
            continue
        }
        p += 1
    }
    len
}

@inline
fn parse_int_or_float(src: Bytes, start: i64, end_pos: i64, mut nums: Vec) -> i64
    requires start >= 0
{
    let len = src.len()
    var p = start
    var neg = false
    if p < len && p < end_pos {
        let b0 = src[p]
        if b0 == 45 { neg = true; p += 1 }
        else if b0 == 43 { p += 1 }
    }
    // Fast path: plain unsigned/signed decimal integer (most common in TOML!)
    var acc: i64 = 0
    var has_dot_or_exp = false
    var has_dash = false
    var is_prefixed = false
    if p + 1 < len && p + 1 < end_pos && src[p] == 48 {
        let b1 = src[p + 1]
        if b1 == 120 || b1 == 111 || b1 == 98 { is_prefixed = true }
    }
    if hint.unlikely(is_prefixed) {
        let base_ch = src[p + 1]
        p += 2
        var base: i64 = 16
        if base_ch == 111 { base = 8 }
        else if base_ch == 98 { base = 2 }
        while p < len && p < end_pos {
            let c = src[p]
            if c == 95 { p += 1; continue }
            var d: i64 = 0
            if c >= 48 && c <= 57 { d = c - 48 }
            else if c >= 97 && c <= 102 { d = c - 87 }
            else if c >= 65 && c <= 70 { d = c - 55 }
            else { break }
            acc = acc * base + d
            p += 1
        }
        if neg { acc = 0 - acc }
        return pack_int(acc, mut nums)
    }
    while p < len && p < end_pos {
        let c = src[p]
        if hint.likely(c >= 48 && c <= 57) {
            acc = acc * 10 + (c - 48)
        } else if c == 95 {
            // numeric underscore separator
        } else if c == 46 || c == 101 || c == 69 {
            has_dot_or_exp = true
            break
        } else if c == 45 || c == 58 || c == 84 || c == 90 {
            has_dash = true
            break
        } else {
            break
        }
        p += 1
    }
    if hint.likely(!has_dot_or_exp && !has_dash) {
        if neg { acc = 0 - acc }
        return pack_int(acc, mut nums)
    }
    if has_dash {
        return pack_str(KIND_DATETIME, start, end_pos - start)
    }
    // Float fast decimal parse (zero-allocation IEEE-754)
    var fval: f64 = acc as f64
    if p < len && p < end_pos && src[p] == 46 {
        p += 1
        var frac: f64 = 0.0
        var scale: f64 = 1.0
        while p < len && p < end_pos {
            let c = src[p]
            if c >= 48 && c <= 57 {
                frac = frac * 10.0 + ((c - 48) as f64)
                scale = scale * 10.0
            } else if c != 95 {
                break
            }
            p += 1
        }
        fval = fval + (frac / scale)
    }
    if p < len && p < end_pos && (src[p] == 101 || src[p] == 69) {
        p += 1
        var eneg = false
        if p < len && p < end_pos {
            if src[p] == 45 { eneg = true; p += 1 }
            else if src[p] == 43 { p += 1 }
        }
        var exp: i64 = 0
        while p < len && p < end_pos {
            let c = src[p]
            if c >= 48 && c <= 57 { exp = exp * 10 + (c - 48) }
            else if c != 95 { break }
            p += 1
        }
        var pow10: f64 = 1.0
        var ei: i64 = 0
        while ei < exp { pow10 = pow10 * 10.0; ei += 1 }
        if eneg { fval = fval / pow10 } else { fval = fval * pow10 }
    }
    if neg { fval = 0.0 - fval }
    let idx = nums.len()
    nums.push(fval as i64)
    (KIND_FLOAT << 60) | (idx & MASK28)
}

// Parse any TOML value into `nodes[target_idx].val`, returning the new cursor position
@hot
fn parse_value(src: Bytes, mut nodes: Vec[CfgNode], mut nums: Vec, target_idx: i64, start: i64) -> i64
    requires start >= 0
{
    let len = src.len()
    var p = skip_ws(src, start, len)
    if p >= len { return p }
    let b = src[p]

    // 1. Basic string `"..."` (SIMD 32B/iter scan!)
    if b == 34 {
        let s_start = p + 1
        var q = scan_dq_simd(src, s_start)
        if hint.likely(q < len && src[q] == 34) {
            nodes[target_idx].val = pack_str(KIND_STR, s_start, q - s_start)
            return q + 1
        }
        q = parse_dq_escaped(src, q, len)
        nodes[target_idx].val = pack_str(KIND_STR_ESC, s_start, q - s_start)
        if q < len { return q + 1 }
        return q
    }

    // 2. Literal string `'...'` (SIMD 32B/iter scan!)
    if b == 39 {
        let s_start = p + 1
        let q = scan_sq_simd(src, s_start)
        nodes[target_idx].val = pack_str(KIND_STR, s_start, q - s_start)
        if q < len { return q + 1 }
        return q
    }

    // 3. Inline array `[ ... ]`
    if b == 91 {
        nodes[target_idx].val = pack_cont(KIND_ARRAY, 0, 0, 0)
        p += 1
        while true {
            p = skip_ws_nl_comments(src, p, len)
            if p >= len { return p }
            if src[p] == 93 { return p + 1 }
            let elem = alloc_node(mut nodes, 0, 0)
            append_child(mut nodes, target_idx, elem)
            p = parse_value(src, mut nodes, mut nums, elem, p)
            p = skip_ws_nl_comments(src, p, len)
            if p < len && src[p] == 44 {
                p += 1
            } else if p < len && src[p] == 93 {
                return p + 1
            } else {
                return p
            }
        }
        return p
    }

    // 4. Inline table `{ k = v, ... }`
    if b == 123 {
        nodes[target_idx].val = pack_cont(KIND_TABLE, 0, 0, FLAG_INLINE)
        p += 1
        while true {
            p = skip_ws(src, p, len)
            if p >= len { return p }
            if src[p] == 125 { return p + 1 }
            let kstart = p
            while p < len && is_bare_key_byte(src[p]) { p += 1 }
            let klen = p - kstart
            p = skip_ws(src, p, len)
            if p < len && src[p] == 61 { p += 1 }
            let child = alloc_node(mut nodes, pack_meta(kstart, klen, 0), 0)
            append_child(mut nodes, target_idx, child)
            p = parse_value(src, mut nodes, mut nums, child, p)
            p = skip_ws(src, p, len)
            if p < len && src[p] == 44 {
                p += 1
            } else if p < len && src[p] == 125 {
                return p + 1
            } else {
                return p
            }
        }
        return p
    }

    // 5. Boolean `true` / `false` (4-byte inline LE compare!)
    if b == 116 && p + 4 <= len && src.read_u32_le(p) == 0x65757274 {
        nodes[target_idx].val = (KIND_BOOL << 60) | 1
        return p + 4
    }
    if b == 102 && p + 5 <= len && src.read_u32_le(p) == 0x736C6166 && src[p + 4] == 101 {
        nodes[target_idx].val = (KIND_BOOL << 60)
        return p + 5
    }

    // 6. Single-pass numbers (int / float) or RFC3339 datetimes (zero double-scan!)
    let vstart = p
    var neg = false
    if b == 45 { neg = true; p += 1 }
    else if b == 43 { p += 1 }

    // Fast path: decimal integer (99% of TOML numeric literals)
    if hint.likely(p < len && src[p] >= 48 && src[p] <= 57) {
        let first_d = src[p]
        if hint.unlikely(first_d == 48 && p + 1 < len && (src[p + 1] == 120 || src[p + 1] == 111 || src[p + 1] == 98)) {
            while p < len {
                let c = src[p]
                if c == 10 || c == 13 || c == 35 || c == 44 || c == 93 || c == 125 || c == 32 || c == 9 { break }
                p += 1
            }
            nodes[target_idx].val = parse_int_or_float(src, vstart, p, mut nums)
            return p
        }
        var acc: i64 = first_d - 48
        p += 1
        var is_plain_int = true
        while p < len {
            let c = src[p]
            if c >= 48 && c <= 57 {
                acc = acc * 10 + (c - 48)
                p += 1
            } else if c == 10 || c == 13 || c == 44 || c == 93 || c == 125 || c == 32 || c == 9 || c == 35 {
                break
            } else if c == 95 {
                p += 1
            } else {
                is_plain_int = false
                break
            }
        }
        if hint.likely(is_plain_int) {
            if neg { acc = 0 - acc }
            nodes[target_idx].val = pack_int(acc, mut nums)
            return p
        }
    }

    while p < len {
        let c = src[p]
        if c == 10 || c == 13 || c == 35 || c == 44 || c == 93 || c == 125 || c == 32 || c == 9 {
            break
        }
        p += 1
    }
    nodes[target_idx].val = parse_int_or_float(src, vstart, p, mut nums)
    p
}

// ---------------------------------------------------------------------------
// Top-Level Pure-Grace SIMD TOML Parser
// ---------------------------------------------------------------------------
struct PureTomlDoc {
    src: Bytes,
    nodes: Vec[CfgNode],
    nums: Vec,
}

@hot
fn parse_toml_pure(take src: Bytes) -> PureTomlDoc {
    let len = src.len()
    // Pre-size flat 16B arena cleanly (~1 node per 12 bytes) to avoid realloc churn
    var est = (len / 12) + 64
    if est < 64 { est = 64 }
    var nodes = Vec[CfgNode].with_capacity(est)
    var nums = Vec.with_capacity(64)

    // Node 0 = root table
    let _ = alloc_node(mut nodes, 0, pack_cont(KIND_TABLE, 0, 0, FLAG_EXPLICIT))
    var cur_table: i64 = 0
    var p: i64 = 0

    // Fast 1-entry cache for repeated `[[services]]` / `[section]` array-of-tables headers!
    var last_aot_off: i64 = -1
    var last_aot_len: i64 = 0
    var last_aot_arr: i64 = 0

    while p < len {
        let b = src[p]
        if b == 10 || b == 13 || b == 32 || b == 9 {
            p += 1
            continue
        }
        if b == 35 {
            p = scan_eol_simd(src, p + 1, len)
            continue
        }

        // Table `[a.b]` or Array-of-Tables `[[a.b]]` header
        if b == 91 {
            var is_aot = false
            p += 1
            if p < len && src[p] == 91 {
                is_aot = true
                p += 1
            }
            p = skip_ws(src, p, len)

            // Fast path for single-segment `[[name]]` repeating same AoT array
            let seg0_start = p
            while p < len && is_bare_key_byte(src[p]) { p += 1 }
            let seg0_len = p - seg0_start
            p = skip_ws(src, p, len)

            if hint.likely(is_aot && seg0_len > 0 && p + 1 < len && src[p] == 93 && src[p + 1] == 93) {
                var arr_node: i64 = 0
                if hint.likely(last_aot_arr != 0 && last_aot_len == seg0_len && src.slice_eq(last_aot_off, seg0_len, src, seg0_start)) {
                    arr_node = last_aot_arr
                } else {
                    arr_node = find_child_slice(src, nodes, 0, seg0_start, seg0_len)
                    if arr_node == 0 {
                        arr_node = alloc_node(mut nodes, pack_meta(seg0_start, seg0_len, 0), pack_cont(KIND_ARRAY, 0, 0, FLAG_AOT))
                        append_child(mut nodes, 0, arr_node)
                    }
                    last_aot_off = seg0_start
                    last_aot_len = seg0_len
                    last_aot_arr = arr_node
                }
                let tbl = alloc_node(mut nodes, 0, pack_cont(KIND_TABLE, 0, 0, FLAG_EXPLICIT))
                append_child(mut nodes, arr_node, tbl)
                cur_table = tbl
                p += 2
                p = scan_eol_simd(src, p, len)
                continue
            }

            // General multi-segment `[a.b.c]` or `[[a.b.c]]` path
            var parent: i64 = 0
            var kstart = seg0_start
            var klen = seg0_len
            while true {
                let is_more = p < len && src[p] == 46
                var found = find_child_slice(src, nodes, parent, kstart, klen)
                if is_more {
                    if found == 0 {
                        found = alloc_node(mut nodes, pack_meta(kstart, klen, 0), pack_cont(KIND_TABLE, 0, 0, 0))
                        append_child(mut nodes, parent, found)
                    } else if node_kind(nodes[found].val) == KIND_ARRAY {
                        found = node_last(nodes[found].val)
                    }
                    parent = found
                    p += 1
                    p = skip_ws(src, p, len)
                    kstart = p
                    while p < len && is_bare_key_byte(src[p]) { p += 1 }
                    klen = p - kstart
                    p = skip_ws(src, p, len)
                } else {
                    if is_aot {
                        if found == 0 {
                            found = alloc_node(mut nodes, pack_meta(kstart, klen, 0), pack_cont(KIND_ARRAY, 0, 0, FLAG_AOT))
                            append_child(mut nodes, parent, found)
                        }
                        let tbl = alloc_node(mut nodes, 0, pack_cont(KIND_TABLE, 0, 0, FLAG_EXPLICIT))
                        append_child(mut nodes, found, tbl)
                        cur_table = tbl
                    } else {
                        if found == 0 {
                            found = alloc_node(mut nodes, pack_meta(kstart, klen, 0), pack_cont(KIND_TABLE, 0, 0, FLAG_EXPLICIT))
                            append_child(mut nodes, parent, found)
                        }
                        cur_table = found
                    }
                    break
                }
            }
            p = scan_eol_simd(src, p, len)
            continue
        }

        // Key-value pair `key = value` or `a.b.c = value`
        var target_tbl = cur_table
        var kstart: i64 = p
        var klen: i64 = 0
        if hint.unlikely(b == 34 || b == 39) {
            kstart = p + 1
            if b == 34 { p = scan_dq_simd(src, kstart) } else { p = scan_sq_simd(src, kstart) }
            klen = p - kstart
            if p < len { p += 1 }
        } else {
            while p < len && is_bare_key_byte(src[p]) { p += 1 }
            klen = p - kstart
        }
        p = skip_ws(src, p, len)

        // Handle dotted keys `a.b.c = val`
        while p < len && src[p] == 46 {
            var sub = find_child_slice(src, nodes, target_tbl, kstart, klen)
            if sub == 0 {
                sub = alloc_node(mut nodes, pack_meta(kstart, klen, 0), pack_cont(KIND_TABLE, 0, 0, 0))
                append_child(mut nodes, target_tbl, sub)
            }
            target_tbl = sub
            p += 1
            p = skip_ws(src, p, len)
            kstart = p
            while p < len && is_bare_key_byte(src[p]) { p += 1 }
            klen = p - kstart
            p = skip_ws(src, p, len)
        }

        if hint.likely(p < len && src[p] == 61) {
            p += 1
            let leaf = alloc_node(mut nodes, pack_meta(kstart, klen, 0), 0)
            append_child(mut nodes, target_tbl, leaf)
            p = parse_value(src, mut nodes, mut nums, leaf, p)
        }
        // Fast path for immediate newline after value
        if hint.likely(p < len && src[p] == 10) {
            p += 1
            continue
        }
        // Skip trailing whitespace / comment to EOL
        while p < len {
            let c = src[p]
            if c == 10 { p += 1; break }
            if c == 13 { p += 1; continue }
            if c == 32 || c == 9 { p += 1; continue }
            if c == 35 { p = scan_eol_simd(src, p + 1, len); break }
            p += 1
        }
    }

    PureTomlDoc { src: src, nodes: nodes, nums: nums }
}

// ---------------------------------------------------------------------------
// Benchmark / Verification Entrypoint
// ---------------------------------------------------------------------------
fn bench_checksum(doc: PureTomlDoc) -> i64 {
    let svcs = find_child_str(doc.src, doc.nodes, 0, "services")
    if svcs == 0 { return -1 }
    var sum: i64 = 0
    var cur = node_first(doc.nodes[svcs].val)
    while cur != 0 {
        var ch = node_first(doc.nodes[cur].val)
        while ch != 0 {
            let m = doc.nodes[ch].meta
            let v = doc.nodes[ch].val
            let k = node_kind(v)
            if k == KIND_INT {
                sum += node_int_val(v, doc.nums)
            } else if k == KIND_BOOL {
                sum += v & 1
            } else if k == KIND_ARRAY {
                var a = node_first(v)
                while a != 0 {
                    sum += 1
                    a = node_next(doc.nodes[a].meta)
                }
            }
            ch = node_next(m)
        }
        cur = node_next(doc.nodes[cur].meta)
    }
    sum
}

fn main() {
    assert(sizeof(CfgNode) == 16, "CfgNode must be exactly 16 bytes")
    if sys.argc() >= 2 {
        let path = sys.arg(1)
        let show_stats = sys.argc() >= 3 && str.eq(sys.arg(2), "--stats")
        let src = fs.read_bytes(path)
        let t0 = time.now_ns()
        let doc = parse_toml_pure(take src)
        let t1 = time.now_ns()
        let ck = bench_checksum(doc)
        let t2 = time.now_ns()
        if show_stats {
            let parse_ms = ((t1 - t0) as f64) / 1000000.0
            let walk_ms = ((t2 - t1) as f64) / 1000000.0
            let mb = (doc.src.len() as f64) / (1024.0 * 1024.0)
            let gbps = ((doc.src.len() as f64) / ((t1 - t0) as f64))
            println("Pure-Grace SIMD TOML Parser (zero C, 16-byte CfgNode)")
            println("  file      : ${doc.src.len()} B (${mb} MiB)")
            println("  nodes     : ${doc.nodes.len()} x ${sizeof(CfgNode)} B = ${doc.nodes.len() * sizeof(CfgNode)} B")
            println("  parse     : ${parse_ms} ms (${gbps} GB/s)")
            println("  walk      : ${walk_ms} ms")
            println("  checksum  : ${ck}")
        } else {
            println(ck)
        }
        return
    }

    // Self-verification when run without arguments
    let sample = Bytes.from_str(
        "# Pure-Grace SIMD TOML self-test\n" +
        "title = \"Grace 0.2.12\"\n" +
        "version = 12\n\n" +
        "[[services]]\n" +
        "name = \"api-0\"\n" +
        "port = 8080\n" +
        "enabled = true\n" +
        "tags = [\"prod\", \"edge\"]\n\n" +
        "[[services]]\n" +
        "name = \"api-1\"\n" +
        "port = 8081\n" +
        "enabled = false\n" +
        "tags = [\"canary\"]\n"
    )
    let doc = parse_toml_pure(take sample)
    let title_n = find_child_str(doc.src, doc.nodes, 0, "title")
    assert(title_n != 0, "title found")
    let title_v = doc.nodes[title_n].val
    assert(doc.src.slice_eq_str(node_str_off(title_v), node_str_len(title_v), "Grace 0.2.12"), "title value")
    let ck = bench_checksum(doc)
    assert(ck == (8080 + 1 + 2 + 8081 + 0 + 1), "checksum exact")
    println("pure-grace SIMD TOML ok: ${doc.nodes.len()} nodes x ${sizeof(CfgNode)} B, checksum=${ck}")
}
