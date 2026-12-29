//! Grace Pure-Grace Zero-Copy SIMD YAML 1.2 Parser & Serializer (`std.yaml`).
//!
//! 100% pure Grace — zero C YAML runtime, zero per-node `malloc`, zero input copying:
//! - Compact 16-byte flat-node arena (`CfgNode`, 4 nodes per 64-byte cache line)
//! - Portable 256-bit `u8x32` hardware SIMD lexing (AVX2 on x86-64, NEON on ARM64)
//! - YAML 1.2 Core Schema scalar typing (null/`~`, bool, dec/hex/oct int, float/`.inf`/`.nan`, strings)
//! - Full block mappings & sequences, compact nesting (`- key: val`, `- - x`), flow `{...}` / `[...]`,
//!   literal (`|`, `|-`, `|+`) & folded (`>`, `>-`, `>+`) block scalars, anchors (`&a`), aliases (`*a`),
//!   merge keys (`<<:`), and multi-document markers (`---` / `...`)
//! - Lazy last-wins open-addressed hash index (0 B overhead for tables <= 16 keys; O(1) lookup for huge maps)
//! - Compact RFC 8259 JSON transcoder & streaming `YamlBuilder`
//! - `YamlDoc` and `YamlBuilder` are RAII-freed automatically at scope exit.

use std.str
use std.bits
use std.math
use std.hint
use std.simd.{u8x32}

// ---------------------------------------------------------------------------
// 16-Byte Flat DOM Node Layout (4 nodes per 64-byte CPU cache line)
// ---------------------------------------------------------------------------
struct CfgNode {
    meta: u64,
    val: u64,
}

const CFG_NULL: i64     = 0
const CFG_BOOL: i64     = 1
const CFG_INT: i64      = 2
const CFG_FLOAT: i64    = 3
const CFG_STR: i64      = 4
const CFG_STR_ESC: i64  = 5
const CFG_DATETIME: i64 = 6
const CFG_ARRAY: i64    = 7
const CFG_TABLE: i64    = 8

const CFG_FLAG_INDEXED: i64 = 8

const CFG_KEY_LONG: i64     = 255
const CFG_KEY_IN_ARENA: i64 = 254

const CFG_STYLE_PLAIN: i64   = 0
const CFG_STYLE_DQ: i64      = 1
const CFG_STYLE_SQ_YAML: i64 = 2

const MASK28: i64          = 0x0FFFFFFF
const META_KEEP_KEY: i64   = 0x0000000FFFFFFFFF
const META_KEEP_NXT: i64   = -68719476736          // 0xFFFFFFF000000000
const VAL_KEEP_TOP: i64    = -72057594037927936    // 0xFF00000000000000
const VAL_KEEP_TOP_F: i64  = -72057593769492481    // 0xFF0000000FFFFFFF
const MASK59: i64          = 0x07FFFFFFFFFFFFFF
const F64_POS_INF: i64     = 0x7FF0000000000000
const F64_NEG_INF: i64     = -4503599627370496     // 0xFFF0000000000000
const F64_QNAN: i64        = 0x7FF8000000000000
const INDEXED_BIT: i64     = 0x0800000000000000    // CFG_FLAG_INDEXED << 56

// ---------------------------------------------------------------------------
// Inline Bit-Packing Helpers
// ---------------------------------------------------------------------------
@inline
fn cfg_key_off(meta: i64) -> i64 { meta & MASK28 }

@inline
fn cfg_key_len_raw(meta: i64) -> i64 { bits.lshr(meta, 28) & 0xFF }

@inline
fn cfg_next(meta: i64) -> i64 { bits.lshr(meta, 36) }

@inline
fn cfg_kind(val: i64) -> i64 { bits.lshr(val, 60) }

@inline
fn cfg_first(val: i64) -> i64 { val & MASK28 }

@inline
fn cfg_last(val: i64) -> i64 { bits.lshr(val, 28) & MASK28 }

@inline
fn cfg_flags(val: i64) -> i64 { bits.lshr(val, 56) & 0xF }

@inline
fn cfg_str_off(val: i64) -> i64 { val & MASK28 }

@inline
fn cfg_str_len(val: i64) -> i64 { bits.lshr(val, 28) & MASK28 }

@inline
fn cfg_str_in_arena(val: i64) -> i64 { bits.lshr(val, 56) & 1 }

@inline
fn cfg_str_style(val: i64) -> i64 { bits.lshr(val, 57) & 7 }

@inline
fn cfg_pack_cont(kind: i64, first: i64, last: i64, flags: i64) -> i64 {
    (kind << 60) | ((flags & 0xF) << 56) | ((last & MASK28) << 28) | (first & MASK28)
}

@inline
fn cfg_pack_str(kind: i64, off: i64, len: i64, in_arena: i64, style: i64) -> i64 {
    (kind << 60) | ((style & 7) << 57) | ((in_arena & 1) << 56) | ((len & MASK28) << 28) | (off & MASK28)
}

@inline
fn cfg_pack_seg(off: i64, len: i64, in_arena: i64) -> i64 {
    ((in_arena & 1) << 56) | ((len & MASK28) << 28) | (off & MASK28)
}

@inline
fn cfg_seg_off(seg: i64) -> i64 { seg & MASK28 }

@inline
fn cfg_seg_len(seg: i64) -> i64 { bits.lshr(seg, 28) & MASK28 }

@inline
fn cfg_seg_arena(seg: i64) -> i64 { bits.lshr(seg, 56) & 1 }

@inline
fn cfg_pack_int(mut nums: Vec, v: i64) -> i64 {
    let top = v >> 58
    if hint.likely(top == 0 || top == -1) {
        return (CFG_INT << 60) | (v & MASK59)
    }
    let idx = nums.len()
    nums.push(v)
    (CFG_INT << 60) | (1 << 59) | (idx & MASK28)
}

@inline
fn cfg_pack_float_bits(mut nums: Vec, fbits: i64) -> i64 {
    let idx = nums.len()
    nums.push(fbits)
    (CFG_FLOAT << 60) | (idx & MASK28)
}

@inline
fn cfg_int_val(val: i64, nums: Vec) -> i64 {
    if hint.likely((val & (1 << 59)) == 0) {
        return (val << 5) >> 5
    }
    nums[val & MASK28]
}

@inline
fn hex_nibble(b: i64) -> i64 {
    if b >= 48 && b <= 57 { return b - 48 }
    let lo = b | 32
    if lo >= 97 && lo <= 102 { return lo - 87 }
    -1
}

@inline
fn pack_frame(node: i64, indent: i64, kind: i64) -> i64 {
    (kind << 60) | ((indent & 0xFFFFFF) << 32) | (node & 0xFFFFFFFF)
}

// ---------------------------------------------------------------------------
// Portable 256-bit Hardware SIMD Scanners (32 bytes/iter on AVX2 & NEON!)
// ---------------------------------------------------------------------------
@hot
@inline
fn scan_eol(s: str, start: i64, end: i64) -> i64 {
    hint.assume(start >= 0)
    let v_lf = u8x32.splat(10)
    let v_cr = u8x32.splat(13)
    var p = start
    while p + 32 <= end {
        let ch = u8x32.load_str(s, p)
        let hit = ch.eq(v_lf) | ch.eq(v_cr)
        if hit.any() { return p + hit.first_set() }
        p += 32
    }
    while p < end {
        let b = s[p]
        if b == 10 || b == 13 { return p }
        p += 1
    }
    end
}

@hot
@inline
fn scan_dq(s: str, start: i64, end: i64) -> i64 {
    hint.assume(start >= 0)
    let v_q = u8x32.splat(34)
    let v_bs = u8x32.splat(92)
    let v_c = u8x32.splat(32)
    var p = start
    while p + 32 <= end {
        let ch = u8x32.load_str(s, p)
        let hit = ch.eq(v_q) | ch.eq(v_bs) | ch.lt(v_c)
        if hit.any() { return p + hit.first_set() }
        p += 32
    }
    while p < end {
        let b = s[p]
        if b == 34 || b == 92 || b < 32 { return p }
        p += 1
    }
    end
}

@hot
@inline
fn scan_sq(s: str, start: i64, end: i64) -> i64 {
    hint.assume(start >= 0)
    let v_q = u8x32.splat(39)
    let v_c = u8x32.splat(32)
    var p = start
    while p + 32 <= end {
        let ch = u8x32.load_str(s, p)
        let hit = ch.eq(v_q) | ch.lt(v_c)
        if hit.any() { return p + hit.first_set() }
        p += 32
    }
    while p < end {
        let b = s[p]
        if b == 39 || b < 32 { return p }
        p += 1
    }
    end
}

// Single-pass 32-byte SIMD scan for ':', '\n', '\r', '#'
@hot
@inline
fn scan_yaml_line(s: str, start: i64, end: i64) -> i64 {
    hint.assume(start >= 0)
    let v_col = u8x32.splat(58)
    let v_lf = u8x32.splat(10)
    let v_cr = u8x32.splat(13)
    let v_h = u8x32.splat(35)
    var p = start
    while p + 32 <= end {
        let ch = u8x32.load_str(s, p)
        let hit = ch.eq(v_col) | ch.eq(v_lf) | ch.eq(v_cr) | ch.eq(v_h)
        if hit.any() { return p + hit.first_set() }
        p += 32
    }
    while p < end {
        let b = s[p]
        if b == 58 || b == 10 || b == 13 || b == 35 { return p }
        p += 1
    }
    end
}

@inline
fn skip_hws(s: str, start: i64, end: i64) -> i64 {
    hint.assume(start >= 0)
    var p = start
    while p < end {
        let b = s[p]
        if b == 32 || b == 9 { p += 1 } else { break }
    }
    p
}

@inline
fn skip_flow_ws(s: str, start: i64, end: i64) -> i64 {
    hint.assume(start >= 0)
    var p = start
    while p < end {
        let b = s[p]
        if b == 32 || b == 9 || b == 10 || b == 13 {
            p += 1
        } else if b == 35 {
            p = scan_eol(s, p + 1, end)
        } else {
            break
        }
    }
    p
}

// ---------------------------------------------------------------------------
// Slice Equality, 4-Byte-Packed SplitMix Hash & Lazy Last-Wins Hash Index
// ---------------------------------------------------------------------------
@inline
fn eq_src_src(s: str, a: i64, b: i64, len: i64) -> bool {
    if len == 0 { return true }
    hint.assume(a >= 0 && b >= 0)
    if s[a] != s[b] { return false }
    if len > 1 && s[a + len - 1] != s[b + len - 1] { return false }
    var i: i64 = 1
    while i + 1 < len {
        if s[a + i] != s[b + i] { return false }
        i += 1
    }
    true
}

@inline
fn eq_src_str_off(s: str, soff: i64, k: str, koff: i64, len: i64) -> bool {
    if len == 0 { return true }
    hint.assume(soff >= 0 && koff >= 0)
    if s[soff] != k[koff] { return false }
    if len > 1 && s[soff + len - 1] != k[koff + len - 1] { return false }
    var i: i64 = 1
    while i + 1 < len {
        if s[soff + i] != k[koff + i] { return false }
        i += 1
    }
    true
}

@cold
fn eq_arena_src(arena: Bytes, aoff: i64, s: str, soff: i64, len: i64) -> bool {
    if len == 0 { return true }
    hint.assume(aoff >= 0 && soff >= 0)
    var i: i64 = 0
    while i < len {
        if arena[aoff + i] != s[soff + i] { return false }
        i += 1
    }
    true
}

@cold
fn eq_arena_arena(arena: Bytes, a: i64, b: i64, len: i64) -> bool {
    if len == 0 { return true }
    hint.assume(a >= 0 && b >= 0)
    var i: i64 = 0
    while i < len {
        if arena[a + i] != arena[b + i] { return false }
        i += 1
    }
    true
}

@cold
fn eq_arena_str_off(arena: Bytes, aoff: i64, k: str, koff: i64, len: i64) -> bool {
    if len == 0 { return true }
    hint.assume(aoff >= 0 && koff >= 0)
    var i: i64 = 0
    while i < len {
        if arena[aoff + i] != k[koff + i] { return false }
        i += 1
    }
    true
}

@inline
fn hash_bytes_src(parent: i64, s: str, off: i64, len: i64) -> i64 {
    hint.assume(off >= 0 && len >= 0)
    var h = bits.mul_wrap(parent, -7046029254386353131) ^ (len << 56)
    var i: i64 = 0
    while i + 4 <= len {
        let p = off + i
        hint.assume(p >= 0)
        let w = s[p] | (s[p + 1] << 8) | (s[p + 2] << 16) | (s[p + 3] << 24)
        h = bits.mul_wrap(h ^ w, -7046029254386353131)
        i += 4
    }
    if i < len {
        let p = off + i
        hint.assume(p >= 0)
        var tail: i64 = s[p]
        if i + 1 < len { tail = tail | (s[p + 1] << 8) }
        if i + 2 < len { tail = tail | (s[p + 2] << 16) }
        h = bits.mul_wrap(h ^ tail, -7046029254386353131)
    }
    h = bits.mul_wrap(h ^ bits.lshr(h, 30), -4658895280553007687)
    h ^ bits.lshr(h, 27)
}

@cold
fn hash_bytes_arena(parent: i64, arena: Bytes, off: i64, len: i64) -> i64 {
    hint.assume(off >= 0)
    var h = bits.mul_wrap(parent, -7046029254386353131) ^ (len << 56)
    var i: i64 = 0
    while i + 4 <= len {
        let w = arena[off + i] | (arena[off + i + 1] << 8) | (arena[off + i + 2] << 16) | (arena[off + i + 3] << 24)
        h = bits.mul_wrap(h ^ w, -7046029254386353131)
        i += 4
    }
    if i < len {
        var tail: i64 = arena[off + i]
        if i + 1 < len { tail = tail | (arena[off + i + 1] << 8) }
        if i + 2 < len { tail = tail | (arena[off + i + 2] << 16) }
        h = bits.mul_wrap(h ^ tail, -7046029254386353131)
    }
    h = bits.mul_wrap(h ^ bits.lshr(h, 30), -4658895280553007687)
    h ^ bits.lshr(h, 27)
}

// ---------------------------------------------------------------------------
// Flat Arena Node Helpers
// ---------------------------------------------------------------------------
@inline
fn alloc_node(mut nodes: Vec[CfgNode], val: i64) -> i64 {
    let id = nodes.len()
    nodes.push(CfgNode { meta: 0, val: val })
    id
}

@inline
fn alloc_node_kv(mut nodes: Vec[CfgNode], meta: i64, val: i64) -> i64 {
    let id = nodes.len()
    nodes.push(CfgNode { meta: meta, val: val })
    id
}

@cold
fn node_set_key_long(doc: YamlDoc, nid: i64, off: i64, len: i64, in_arena: i64) {
    var nodes = doc.nodes
    var nums = doc.nums
    let idx = nums.len()
    nums.push(cfg_pack_seg(off, len, in_arena))
    let m = nodes[nid].meta
    nodes[nid].meta = (m & META_KEEP_NXT) | (CFG_KEY_LONG << 28) | (idx & MASK28)
}

@inline
fn node_set_key(doc: YamlDoc, nid: i64, off: i64, len: i64, in_arena: i64) {
    if hint.likely(in_arena == 0 && len < CFG_KEY_IN_ARENA && off <= MASK28) {
        var nodes = doc.nodes
        let m = nodes[nid].meta
        nodes[nid].meta = (m & META_KEEP_NXT) | ((len & 0xFF) << 28) | (off & MASK28)
    } else {
        node_set_key_long(doc, nid, off, len, in_arena)
    }
}

@inline
fn container_append(mut nodes: Vec[CfgNode], parent: i64, child: i64) {
    let pv = nodes[parent].val
    let last = cfg_last(pv)
    let c28 = child & MASK28
    if last == 0 {
        nodes[parent].val = (pv & VAL_KEEP_TOP) | (c28 << 28) | c28
    } else {
        nodes[last].meta = (nodes[last].meta & META_KEEP_KEY) | (c28 << 36)
        nodes[parent].val = (pv & VAL_KEEP_TOP_F) | (c28 << 28)
    }
}

// ---------------------------------------------------------------------------
// Out-of-Line Hash Index (lazy on lookup, last-wins semantics)
// ---------------------------------------------------------------------------
fn node_key_eq_seg(doc: YamlDoc, meta: i64, koff: i64, klen: i64, k_arena: i64) -> bool {
    let raw_kl = cfg_key_len_raw(meta)
    if hint.likely(raw_kl < CFG_KEY_IN_ARENA) {
        if raw_kl != klen { return false }
        if hint.likely(k_arena == 0) {
            return eq_src_src(doc.src, cfg_key_off(meta), koff, klen)
        }
        return eq_arena_src(doc.arena, koff, doc.src, cfg_key_off(meta), klen)
    }
    let e = doc.nums[cfg_key_off(meta)]
    let elen = cfg_seg_len(e)
    if elen != klen { return false }
    let eoff = cfg_seg_off(e)
    let e_ar = cfg_seg_arena(e)
    if e_ar == 0 && k_arena == 0 { return eq_src_src(doc.src, eoff, koff, klen) }
    if e_ar != 0 && k_arena != 0 { return eq_arena_arena(doc.arena, eoff, koff, klen) }
    if e_ar != 0 { return eq_arena_src(doc.arena, eoff, doc.src, koff, klen) }
    eq_arena_src(doc.arena, koff, doc.src, eoff, klen)
}

fn hash_node_key(doc: YamlDoc, parent: i64, meta: i64) -> i64 {
    let raw_kl = cfg_key_len_raw(meta)
    if hint.likely(raw_kl < CFG_KEY_IN_ARENA) {
        return hash_bytes_src(parent, doc.src, cfg_key_off(meta), raw_kl)
    }
    let e = doc.nums[cfg_key_off(meta)]
    let eoff = cfg_seg_off(e)
    let elen = cfg_seg_len(e)
    if cfg_seg_arena(e) == 0 { return hash_bytes_src(parent, doc.src, eoff, elen) }
    hash_bytes_arena(parent, doc.arena, eoff, elen)
}

@cold
fn ht_grow(doc: YamlDoc, min_cap: i64) {
    let s = doc.src
    if doc.src_len > 0 && s[0] < 0 { return }
    var ht = doc.ht
    let olen = ht.len()
    var ocap: i64 = 0
    var used: i64 = 0
    if olen > 1 {
        ocap = olen - 1
        used = ht[ocap]
    }
    var ncap: i64 = 64
    if ocap > 0 { ncap = ocap * 2 }
    while ncap < min_cap { ncap = ncap * 2 }
    let nmask = ncap - 1

    if ocap == 0 {
        ht.reserve(ncap + 1)
        var i: i64 = 0
        while i <= ncap { ht.push(0); i += 1 }
        return
    }

    var old_copy = Vec.with_capacity(used)
    var i: i64 = 0
    while i < ocap {
        let ent = ht[i]
        if ent != 0 { old_copy.push(ent) }
        i += 1
    }
    ht.clear()
    ht.reserve(ncap + 1)
    i = 0
    while i <= ncap { ht.push(0); i += 1 }

    let nodes = doc.nodes
    let nent = old_copy.len()
    i = 0
    while i < nent {
        let ent = old_copy[i]
        let pid = bits.lshr(ent, 32)
        let nid = ent & 0xFFFFFFFF
        let m = nodes[nid].meta
        let rkl = cfg_key_len_raw(m)
        let h = if hint.likely(rkl < CFG_KEY_IN_ARENA) {
            hash_bytes_src(pid, s, cfg_key_off(m), rkl)
        } else {
            hash_node_key(doc, pid, m)
        }
        var pos = h & nmask
        while ht[pos] != 0 { pos = (pos + 1) & nmask }
        ht[pos] = ent
        i += 1
    }
    ht[ncap] = used
}

fn ht_put_seg(doc: YamlDoc, parent: i64, nid: i64, koff: i64, klen: i64, k_arena: i64) {
    let s = doc.src
    if doc.src_len > 0 && s[0] < 0 { return }
    var ht = doc.ht
    let hlen = ht.len()
    var cap: i64 = 0
    var used: i64 = 0
    if hlen > 1 {
        cap = hlen - 1
        used = ht[cap]
    }
    if hint.unlikely((used + 1) * 4 >= cap * 3) {
        ht_grow(doc, used * 2 + 64)
        cap = ht.len() - 1
        used = ht[cap]
    }
    let mask = cap - 1
    let h = if hint.likely(k_arena == 0) { hash_bytes_src(parent, s, koff, klen) } else { hash_bytes_arena(parent, doc.arena, koff, klen) }
    var pos = h & mask
    let p_hi = parent << 32
    let nodes = doc.nodes
    while true {
        let ent = ht[pos]
        if ent == 0 {
            ht[pos] = p_hi | nid
            ht[cap] = used + 1
            return
        }
        if bits.lshr(ent, 32) == parent {
            let enid = ent & 0xFFFFFFFF
            if node_key_eq_seg(doc, nodes[enid].meta, koff, klen, k_arena) {
                ht[pos] = p_hi | nid
                return
            }
        }
        pos = (pos + 1) & mask
    }
}

@cold
fn table_promote_ht(doc: YamlDoc, parent: i64, est_count: i64) {
    let s = doc.src
    if doc.src_len > 0 && s[0] < 0 { return }
    var nodes = doc.nodes
    let pv = nodes[parent].val
    if (pv & INDEXED_BIT) != 0 { return }
    nodes[parent].val = pv | INDEXED_BIT

    // Pre-size hash table ONCE for all `est_count` entries (eliminates 9x rehashes!)
    var ht = doc.ht
    let hlen = ht.len()
    let cap0 = if hlen > 1 { hlen - 1 } else { 0 }
    var used = if hlen > 1 { ht[cap0] } else { 0 }
    let need_cap = ((used + est_count + 1) * 4) / 3 + 16
    if need_cap > cap0 {
        ht_grow(doc, need_cap)
    }
    let cap = ht.len() - 1
    let mask = cap - 1
    let p_hi = parent << 32
    let nums = doc.nums
    var cur = cfg_first(pv)
    while cur != 0 {
        let m = nodes[cur].meta
        let raw_kl = cfg_key_len_raw(m)
        if hint.likely(raw_kl < CFG_KEY_IN_ARENA) {
            let koff = cfg_key_off(m)
            var pos = hash_bytes_src(parent, s, koff, raw_kl) & mask
            while true {
                let ent = ht[pos]
                if ent == 0 {
                    ht[pos] = p_hi | cur
                    used += 1
                    break
                }
                if bits.lshr(ent, 32) == parent {
                    let enid = ent & 0xFFFFFFFF
                    let em = nodes[enid].meta
                    if cfg_key_len_raw(em) == raw_kl && eq_src_src(s, cfg_key_off(em), koff, raw_kl) {
                        ht[pos] = p_hi | cur
                        break
                    }
                }
                pos = (pos + 1) & mask
            }
        } else {
            ht[cap] = used
            let e = nums[cfg_key_off(m)]
            ht_put_seg(doc, parent, cur, cfg_seg_off(e), cfg_seg_len(e), cfg_seg_arena(e))
            used = ht[ht.len() - 1]
        }
        cur = cfg_next(m)
    }
    ht[ht.len() - 1] = used
}

fn table_lookup_lazy(doc: YamlDoc, tbl_id: i64, k: str, k_off: i64, klen: i64) -> i64 {
    let nodes = doc.nodes
    let s = doc.src
    if klen > 0 && k[k_off] < 0 { return 0 }
    if doc.src_len > 0 && s[0] < 0 { return 0 }
    let pv = nodes[tbl_id].val
    if (pv & INDEXED_BIT) != 0 {
        let ht = doc.ht
        let mask = ht.len() - 2
        var pos = hash_bytes_src(tbl_id, k, k_off, klen) & mask
        while true {
            let ent = ht[pos]
            if ent == 0 { return 0 }
            if bits.lshr(ent, 32) == tbl_id {
                let nid = ent & 0xFFFFFFFF
                let m = nodes[nid].meta
                let raw_kl = cfg_key_len_raw(m)
                if hint.likely(raw_kl < CFG_KEY_IN_ARENA) {
                    if raw_kl == klen {
                        let eo = cfg_key_off(m)
                        if klen == 0 || eq_src_str_off(s, eo, k, k_off, klen) { return nid }
                    }
                } else {
                    let e = doc.nums[cfg_key_off(m)]
                    if cfg_seg_len(e) == klen {
                        let eoff = cfg_seg_off(e)
                        if cfg_seg_arena(e) == 0 {
                            if eq_src_str_off(s, eoff, k, k_off, klen) { return nid }
                        } else if eq_arena_str_off(doc.arena, eoff, k, k_off, klen) {
                            return nid
                        }
                    }
                }
            }
            pos = (pos + 1) & mask
        }
    }
    var cur = cfg_first(pv)
    var steps: i64 = 0
    var match_id: i64 = 0
    let k0 = if klen > 0 { k[k_off] } else { 0 }
    while cur != 0 {
        steps += 1
        let m = nodes[cur].meta
        let raw_kl = cfg_key_len_raw(m)
        if hint.likely(raw_kl < CFG_KEY_IN_ARENA) {
            if raw_kl == klen {
                let eo = cfg_key_off(m)
                if klen == 0 || (s[eo] == k0 && eq_src_str_off(s, eo, k, k_off, klen)) { match_id = cur }
            }
        } else {
            let e = doc.nums[cfg_key_off(m)]
            if cfg_seg_len(e) == klen {
                let eoff = cfg_seg_off(e)
                if cfg_seg_arena(e) == 0 {
                    if eq_src_str_off(s, eoff, k, k_off, klen) { match_id = cur }
                } else if eq_arena_str_off(doc.arena, eoff, k, k_off, klen) {
                    match_id = cur
                }
            }
        }
        cur = cfg_next(m)
    }
    if steps > 16 {
        table_promote_ht(doc, tbl_id, steps)
    }
    match_id
}

fn table_has_key_seg(doc: YamlDoc, parent: i64, koff: i64, klen: i64, k_ar: i64) -> bool {
    let nodes = doc.nodes
    var cur = cfg_first(nodes[parent].val)
    while cur != 0 {
        let m = nodes[cur].meta
        if node_key_eq_seg(doc, m, koff, klen, k_ar) { return true }
        cur = cfg_next(m)
    }
    false
}

// ---------------------------------------------------------------------------
// UTF-8 Emitter, String Unescaper & Fast IEEE-754 Float Parser
// ---------------------------------------------------------------------------
@inline
fn push_utf8(mut out: Bytes, cp: i64) {
    if cp < 0x80 {
        out.push(cp)
    } else if cp < 0x800 {
        out.push(0xC0 | (cp >> 6))
        out.push(0x80 | (cp & 0x3F))
    } else if cp < 0x10000 {
        out.push(0xE0 | (cp >> 12))
        out.push(0x80 | ((cp >> 6) & 0x3F))
        out.push(0x80 | (cp & 0x3F))
    } else if cp <= 0x10FFFF {
        out.push(0xF0 | (cp >> 18))
        out.push(0x80 | ((cp >> 12) & 0x3F))
        out.push(0x80 | ((cp >> 6) & 0x3F))
        out.push(0x80 | (cp & 0x3F))
    }
}

fn unescape_into_bytes(s: str, off: i64, len: i64, style: i64, mut out: Bytes) {
    hint.assume(off >= 0)
    out.reserve(len)
    if style == CFG_STYLE_SQ_YAML {
        var i: i64 = 0
        while i < len {
            let c = s[off + i]
            if c == 39 && i + 1 < len && s[off + i + 1] == 39 {
                out.push(39)
                i += 2
            } else {
                out.push(c)
                i += 1
            }
        }
        return
    }
    var i: i64 = 0
    while i < len {
        let ch = s[off + i]
        if ch == 92 && i + 1 < len {
            i += 1
            let e = s[off + i]
            if e == 48 { out.push(0) }
            else if e == 97 { out.push(7) }
            else if e == 98 { out.push(8) }
            else if e == 116 || e == 9 { out.push(9) }
            else if e == 110 { out.push(10) }
            else if e == 118 { out.push(11) }
            else if e == 102 { out.push(12) }
            else if e == 114 { out.push(13) }
            else if e == 101 { out.push(27) }
            else if e == 32 { out.push(32) }
            else if e == 34 { out.push(34) }
            else if e == 47 { out.push(47) }
            else if e == 92 { out.push(92) }
            else if e == 120 && i + 2 < len {
                let h0 = hex_nibble(s[off + i + 1])
                let h1 = hex_nibble(s[off + i + 2])
                if h0 >= 0 && h1 >= 0 { push_utf8(mut out, (h0 << 4) | h1); i += 2 }
                else { out.push(120) }
            } else if e == 117 && i + 4 < len {
                let h0 = hex_nibble(s[off + i + 1])
                let h1 = hex_nibble(s[off + i + 2])
                let h2 = hex_nibble(s[off + i + 3])
                let h3 = hex_nibble(s[off + i + 4])
                if h0 >= 0 && h1 >= 0 && h2 >= 0 && h3 >= 0 {
                    push_utf8(mut out, (h0 << 12) | (h1 << 8) | (h2 << 4) | h3)
                    i += 4
                } else {
                    out.push(117)
                }
            } else if e == 85 && i + 8 < len {
                var cp: i64 = 0
                var ok = true
                var k: i64 = 1
                while k <= 8 {
                    let h = hex_nibble(s[off + i + k])
                    if h < 0 { ok = false; break }
                    cp = (cp << 4) | h
                    k += 1
                }
                if ok && cp <= 0x10FFFF { push_utf8(mut out, cp); i += 8 }
                else { out.push(85) }
            } else {
                out.push(e)
            }
            i += 1
        } else {
            out.push(ch)
            i += 1
        }
    }
}

@inline
fn pow10_exact(e: i64) -> f64 {
    var r: f64 = 1.0
    if (e & 1) != 0 { r = r * 10.0 }
    if (e & 2) != 0 { r = r * 100.0 }
    if (e & 4) != 0 { r = r * 10000.0 }
    if (e & 8) != 0 { r = r * 100000000.0 }
    if (e & 16) != 0 { r = r * 10000000000000000.0 }
    r
}

fn parse_f64_slice_yaml(s: str, start: i64, len: i64, mut out_bits: i64) -> bool {
    if len <= 0 { return false }
    hint.assume(start >= 0)
    var i: i64 = 0
    var neg = false
    let c0 = s[start]
    if c0 == 45 { neg = true; i = 1 }
    else if c0 == 43 { i = 1 }
    if i >= len { return false }

    var mant: i64 = 0
    var digits: i64 = 0
    var frac_digits: i64 = 0
    var has_dot = false
    var has_exp = false
    var overflow_mant = false

    while i < len {
        let c = s[start + i]
        if c >= 48 && c <= 57 {
            if digits < 18 { mant = mant * 10 + (c - 48) }
            else { overflow_mant = true }
            digits += 1
            i += 1
        } else {
            break
        }
    }

    if i < len && s[start + i] == 46 {
        has_dot = true
        i += 1
        while i < len {
            let c = s[start + i]
            if c >= 48 && c <= 57 {
                if digits < 18 {
                    mant = mant * 10 + (c - 48)
                    frac_digits += 1
                } else {
                    overflow_mant = true
                }
                digits += 1
                i += 1
            } else {
                break
            }
        }
    }
    if digits == 0 { return false }

    var exp_val: i64 = 0
    if i < len && (s[start + i] == 101 || s[start + i] == 69) {
        has_exp = true
        i += 1
        var eneg = false
        if i < len && (s[start + i] == 45 || s[start + i] == 43) {
            eneg = (s[start + i] == 45)
            i += 1
        }
        var edig: i64 = 0
        while i < len {
            let c = s[start + i]
            if c >= 48 && c <= 57 {
                if exp_val < 10000 { exp_val = exp_val * 10 + (c - 48) }
                edig += 1
                i += 1
            } else {
                break
            }
        }
        if edig == 0 { return false }
        if eneg { exp_val = 0 - exp_val }
    }
    if i != len { return false }
    if !has_dot && !has_exp { return false }

    let total_exp = exp_val - frac_digits
    if hint.likely(!overflow_mant && total_exp >= -22 && total_exp <= 22) {
        var d: f64 = mant as f64
        if total_exp > 0 { d = d * pow10_exact(total_exp) }
        else if total_exp < 0 { d = d / pow10_exact(0 - total_exp) }
        if neg { d = 0.0 - d }
        out_bits = math.f64_to_bits(d)
        return true
    }
    out_bits = str.parse_f64_bits(str.slice(s, start, start + len))
    true
}

// ---------------------------------------------------------------------------
// Anchors, Deep-Cloning & Merge Key Helpers (`&a`, `*a`, `<<:`)
// ---------------------------------------------------------------------------
@cold
fn reg_anchor(s: str, mut a_off: Vec, mut a_len: Vec, mut a_node: Vec, off: i64, len: i64, node: i64) {
    if len <= 0 { return }
    let n = a_off.len()
    var i: i64 = 0
    while i < n {
        if a_len[i] == len && eq_src_src(s, a_off[i], off, len) {
            a_node[i] = node
            return
        }
        i += 1
    }
    a_off.push(off)
    a_len.push(len)
    a_node.push(node)
}

@cold
fn find_anchor(s: str, a_off: Vec, a_len: Vec, a_node: Vec, off: i64, len: i64) -> i64 {
    var i = a_off.len() - 1
    while i >= 0 {
        if a_len[i] == len && eq_src_src(s, a_off[i], off, len) {
            return a_node[i]
        }
        i -= 1
    }
    0
}

@cold
fn clone_node(mut nodes: Vec[CfgNode], src_id: i64, depth: i64) -> i64 {
    if src_id == 0 || depth > 64 { return alloc_node(mut nodes, CFG_NULL << 60) }
    let sv = nodes[src_id].val
    let k = cfg_kind(sv)
    if k != CFG_TABLE && k != CFG_ARRAY {
        return alloc_node(mut nodes, sv)
    }
    let dst = alloc_node(mut nodes, cfg_pack_cont(k, 0, 0, 0))
    var cur = cfg_first(sv)
    while cur != 0 {
        let cm = nodes[cur].meta
        let nxt = cfg_next(cm)
        let ch = clone_node(mut nodes, cur, depth + 1)
        if k == CFG_TABLE {
            nodes[ch].meta = (nodes[ch].meta & META_KEEP_NXT) | (cm & META_KEEP_KEY)
        }
        container_append(mut nodes, dst, ch)
        cur = nxt
    }
    dst
}

@cold
fn merge_into_table(doc: YamlDoc, dst_tbl: i64, src_tbl: i64) {
    var nodes = doc.nodes
    if src_tbl == 0 || cfg_kind(nodes[src_tbl].val) != CFG_TABLE { return }
    var cur = cfg_first(nodes[src_tbl].val)
    while cur != 0 {
        let cm = nodes[cur].meta
        let nxt = cfg_next(cm)
        let raw_kl = cfg_key_len_raw(cm)
        var koff: i64 = 0
        var klen: i64 = 0
        var k_ar: i64 = 0
        if raw_kl < CFG_KEY_IN_ARENA {
            koff = cfg_key_off(cm)
            klen = raw_kl
        } else {
            let e = doc.nums[cfg_key_off(cm)]
            koff = cfg_seg_off(e)
            klen = cfg_seg_len(e)
            k_ar = cfg_seg_arena(e)
        }
        if !table_has_key_seg(doc, dst_tbl, koff, klen, k_ar) {
            let ch = clone_node(mut nodes, cur, 0)
            nodes[ch].meta = (nodes[ch].meta & META_KEEP_NXT) | (cm & META_KEEP_KEY)
            container_append(mut nodes, dst_tbl, ch)
        }
        cur = nxt
    }
}

// ---------------------------------------------------------------------------
// YAML 1.2 Core Schema Scalar Typing & Quoting
// ---------------------------------------------------------------------------
@hot
@inline
fn type_plain_scalar(s: str, start: i64, len: i64, mut nums: Vec) -> i64 {
    if len <= 0 { return CFG_NULL << 60 }
    hint.assume(start >= 0)
    let c0 = s[start]

    // Fast path for plain strings starting with non-numeric/non-keyword bytes
    if c0 >= 97 && c0 <= 122 {
        if c0 != 116 && c0 != 102 && c0 != 110 {
            return cfg_pack_str(CFG_STR, start, len, 0, CFG_STYLE_PLAIN)
        }
    }

    // Null: ~, null, Null, NULL
    if len == 1 && c0 == 126 { return CFG_NULL << 60 }
    if len == 4 && (c0 == 110 || c0 == 78) {
        if eq_src_str_off(s, start, "null", 0, 4) || eq_src_str_off(s, start, "Null", 0, 4) || eq_src_str_off(s, start, "NULL", 0, 4) {
            return CFG_NULL << 60
        }
    }

    // Booleans: true/True/TRUE, false/False/FALSE
    if len == 4 && (c0 == 116 || c0 == 84) {
        if eq_src_str_off(s, start, "true", 0, 4) || eq_src_str_off(s, start, "True", 0, 4) || eq_src_str_off(s, start, "TRUE", 0, 4) {
            return (CFG_BOOL << 60) | 1
        }
    }
    if len == 5 && (c0 == 102 || c0 == 70) {
        if eq_src_str_off(s, start, "false", 0, 5) || eq_src_str_off(s, start, "False", 0, 5) || eq_src_str_off(s, start, "FALSE", 0, 5) {
            return CFG_BOOL << 60
        }
    }

    // Special floats: .inf, +.inf, -.inf, .nan (case-insensitive)
    if (c0 == 46 || ((c0 == 43 || c0 == 45) && len >= 2 && s[start + 1] == 46)) && (len == 4 || len == 5) {
        let neg = c0 == 45
        let base = if c0 == 46 { start + 1 } else { start + 2 }
        let rem = (start + len) - base
        if rem == 3 {
            let b0 = s[base] | 32
            let b1 = s[base + 1] | 32
            let b2 = s[base + 2] | 32
            if b0 == 105 && b1 == 110 && b2 == 102 {
                return cfg_pack_float_bits(mut nums, if neg { F64_NEG_INF } else { F64_POS_INF })
            }
            if b0 == 110 && b1 == 97 && b2 == 110 && c0 == 46 {
                return cfg_pack_float_bits(mut nums, F64_QNAN)
            }
        }
    }

    // Numbers: hex (0x), octal (0o), decimal int, float
    if (c0 >= 48 && c0 <= 57) || c0 == 45 || c0 == 43 || c0 == 46 {
        if len >= 3 && c0 == 48 && (s[start + 1] == 120 || s[start + 1] == 111) {
            let base = if s[start + 1] == 120 { 16 } else { 8 }
            var uv: i64 = 0
            var ok = true
            var i: i64 = 2
            while i < len {
                let d = hex_nibble(s[start + i])
                if d < 0 || d >= base { ok = false; break }
                uv = bits.add_wrap(bits.mul_wrap(uv, base), d)
                i += 1
            }
            if ok { return cfg_pack_int(mut nums, uv) }
        }
        var i: i64 = 0
        var neg = false
        if c0 == 45 { neg = true; i = 1 }
        else if c0 == 43 { i = 1 }
        if i < len {
            var all_dig = true
            var uv: i64 = 0
            var k = i
            while k < len {
                let ck = s[start + k]
                if ck >= 48 && ck <= 57 {
                    uv = bits.add_wrap(bits.mul_wrap(uv, 10), ck - 48)
                } else {
                    all_dig = false
                    break
                }
                k += 1
            }
            if all_dig {
                let iv = if neg { bits.sub_wrap(0, uv) } else { uv }
                return cfg_pack_int(mut nums, iv)
            }
            var fbits: i64 = 0
            if parse_f64_slice_yaml(s, start, len, mut fbits) {
                return cfg_pack_float_bits(mut nums, fbits)
            }
        }
    }
    cfg_pack_str(CFG_STR, start, len, 0, CFG_STYLE_PLAIN)
}

@hot
@inline
fn parse_dq_str(s: str, start: i64, end: i64, mut out_val: i64) -> i64 {
    hint.assume(start >= 0)
    var p = start + 1
    let st = p
    var has_esc = false
    while p < end {
        p = scan_dq(s, p, end)
        if p >= end { return -1 }
        let c = s[p]
        if hint.likely(c == 34) {
            let kind = if has_esc { CFG_STR_ESC } else { CFG_STR }
            out_val = cfg_pack_str(kind, st, p - st, 0, CFG_STYLE_DQ)
            return p + 1
        }
        if c == 92 {
            has_esc = true
            p += 2
            if p > end { return -1 }
            continue
        }
        p += 1
    }
    -1
}

@inline
fn parse_sq_str(s: str, start: i64, end: i64, mut out_val: i64) -> i64 {
    hint.assume(start >= 0)
    var p = start + 1
    let st = p
    var has_esc = false
    while p < end {
        p = scan_sq(s, p, end)
        if p >= end { return -1 }
        let c = s[p]
        if c == 39 {
            if p + 1 < end && s[p + 1] == 39 {
                has_esc = true
                p += 2
                continue
            }
            let kind = if has_esc { CFG_STR_ESC } else { CFG_STR }
            out_val = cfg_pack_str(kind, st, p - st, 0, CFG_STYLE_SQ_YAML)
            return p + 1
        }
        p += 1
    }
    -1
}

@inline
fn strip_inline_comment(s: str, st: i64, le: i64) -> i64 {
    hint.assume(st >= 0)
    var p = st
    while p < le {
        if s[p] == 35 && (p == st || s[p - 1] == 32 || s[p - 1] == 9) {
            break
        }
        p += 1
    }
    var ve = p
    while ve > st && (s[ve - 1] == 32 || s[ve - 1] == 9) { ve -= 1 }
    ve
}

@inline
fn find_map_colon(s: str, start: i64, le: i64) -> i64 {
    hint.assume(start >= 0)
    var p = start
    if p < le && (s[p] == 34 || s[p] == 39) {
        let q = s[p]
        p += 1
        while p < le {
            if q == 34 && s[p] == 92 { p += 2; continue }
            if q == 39 && s[p] == 39 && p + 1 < le && s[p + 1] == 39 { p += 2; continue }
            if s[p] == q { p += 1; break }
            p += 1
        }
        p = skip_hws(s, p, le)
        if p < le && s[p] == 58 && (p + 1 >= le || s[p + 1] == 32 || s[p + 1] == 9) { return p }
        return -1
    }
    var depth: i64 = 0
    while p < le {
        let c = s[p]
        if c == 34 || c == 39 {
            p += 1
            while p < le {
                if c == 34 && s[p] == 92 { p += 2; continue }
                if s[p] == c { p += 1; break }
                p += 1
            }
            continue
        }
        if c == 91 || c == 123 { depth += 1; p += 1; continue }
        if c == 93 || c == 125 { if depth > 0 { depth -= 1 }; p += 1; continue }
        if depth == 0 {
            if c == 35 && (p == start || s[p - 1] == 32 || s[p - 1] == 9) { return -1 }
            if c == 58 && (p + 1 >= le || s[p + 1] == 32 || s[p + 1] == 9) { return p }
        }
        p += 1
    }
    -1
}

// ---------------------------------------------------------------------------
// Flow Collection Parser (`[...]` and `{...}`), compact `doc: YamlDoc`
// ---------------------------------------------------------------------------
fn parse_flow_scalar(s: str, start: i64, end: i64, stop_colon: bool, mut nums: Vec, mut out_val: i64) -> i64 {
    hint.assume(start >= 0)
    var p = start
    if p >= end { return -1 }
    if s[p] == 34 { return parse_dq_str(s, p, end, mut out_val) }
    if s[p] == 39 { return parse_sq_str(s, p, end, mut out_val) }
    let st = p
    while p < end {
        let c = s[p]
        if c == 44 || c == 93 || c == 125 || c == 10 || c == 13 { break }
        if stop_colon && c == 58 && (p + 1 >= end || s[p + 1] == 32 || s[p + 1] == 9 || s[p + 1] == 44 || s[p + 1] == 125 || s[p + 1] == 93 || s[p + 1] == 10 || s[p + 1] == 13) {
            break
        }
        if c == 35 && p > st && (s[p - 1] == 32 || s[p - 1] == 9) { break }
        p += 1
    }
    var ve = p
    while ve > st && (s[ve - 1] == 32 || s[ve - 1] == 9) { ve -= 1 }
    out_val = type_plain_scalar(s, st, ve - st, mut nums)
    p
}

@hot
fn parse_flow(doc: YamlDoc, start: i64, mut a_off: Vec, mut a_len: Vec, mut a_node: Vec, mut out_nid: i64, depth: i64) -> i64 {
    let s = doc.src
    let end = doc.src_len
    if depth > 128 { return -1 }
    hint.assume(start >= 0)
    if end > 0 && s[0] < 0 { return -1 }
    var nodes = doc.nodes
    var nums = doc.nums
    var p = skip_flow_ws(s, start, end)
    if p >= end { return -1 }
    var anch_off: i64 = -1
    var anch_len: i64 = 0
    if hint.unlikely(s[p] == 38) {
        p += 1
        anch_off = p
        while p < end && s[p] != 32 && s[p] != 9 && s[p] != 10 && s[p] != 13 && s[p] != 44 && s[p] != 93 && s[p] != 125 { p += 1 }
        anch_len = p - anch_off
        p = skip_flow_ws(s, p, end)
        if p >= end { return -1 }
    }
    let ch = s[p]
    if hint.unlikely(ch == 42) {
        p += 1
        let al = p
        while p < end && s[p] != 32 && s[p] != 9 && s[p] != 10 && s[p] != 13 && s[p] != 44 && s[p] != 93 && s[p] != 125 { p += 1 }
        let ref_id = find_anchor(s, a_off, a_len, a_node, al, p - al)
        let cl = clone_node(mut nodes, ref_id, 0)
        if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, cl) }
        out_nid = cl
        return p
    }
    if ch == 91 {
        p += 1
        let arr = alloc_node(mut nodes, cfg_pack_cont(CFG_ARRAY, 0, 0, 0))
        if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, arr) }
        while true {
            while p < end && (s[p] == 32 || s[p] == 9) { p += 1 }
            if p >= end { return -1 }
            var ec = s[p]
            if ec == 10 || ec == 13 || ec == 35 {
                p = skip_flow_ws(s, p, end)
                if p >= end { return -1 }
                ec = s[p]
            }
            if ec == 93 { p += 1; break }
            // Fast inline elements inside `[...]` (int / plain word / "..." -> zero recursion!)
            var elem: i64 = 0
            if ec >= 49 && ec <= 57 {
                var uv: i64 = ec - 48
                var q = p + 1
                var digs: i64 = 1
                while q < end && digs < 18 {
                    let d = s[q] - 48
                    if d >= 0 && d <= 9 { uv = uv * 10 + d; q += 1; digs += 1 } else { break }
                }
                if hint.likely(q < end && (s[q] == 44 || s[q] == 93 || s[q] == 32 || s[q] == 9)) {
                    elem = alloc_node(mut nodes, (CFG_INT << 60) | (uv & MASK59))
                    p = q
                } else {
                    p = parse_flow(doc, p, mut a_off, mut a_len, mut a_node, mut elem, depth + 1)
                    if p < 0 { return -1 }
                }
            } else if ec == 34 {
                var sv: i64 = 0
                p = parse_dq_str(s, p, end, mut sv)
                if p < 0 { return -1 }
                elem = alloc_node(mut nodes, sv)
            } else if ec != 91 && ec != 123 && ec != 38 && ec != 42 && ec != 39 {
                let st = p
                while p < end {
                    let c = s[p]
                    if c == 44 || c == 93 || c == 125 || c == 10 || c == 13 { break }
                    if c == 35 && p > st && (s[p - 1] == 32 || s[p - 1] == 9) { break }
                    p += 1
                }
                var ve = p
                while ve > st && (s[ve - 1] == 32 || s[ve - 1] == 9) { ve -= 1 }
                elem = alloc_node(mut nodes, type_plain_scalar(s, st, ve - st, mut nums))
            } else {
                p = parse_flow(doc, p, mut a_off, mut a_len, mut a_node, mut elem, depth + 1)
                if p < 0 { return -1 }
            }
            container_append(mut nodes, arr, elem)
            if hint.likely(p < end && s[p] == 44) { p += 1; continue }
            if hint.likely(p < end && s[p] == 93) { p += 1; break }
            p = skip_flow_ws(s, p, end)
            if p >= end { return -1 }
            let nc = s[p]
            if nc == 44 { p += 1; continue }
            if nc == 93 { p += 1; break }
            return -1
        }
        out_nid = arr
        return p
    }
    if ch == 123 {
        p += 1
        let tbl = alloc_node(mut nodes, cfg_pack_cont(CFG_TABLE, 0, 0, 0))
        if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, tbl) }
        while true {
            while p < end && (s[p] == 32 || s[p] == 9) { p += 1 }
            if p >= end { return -1 }
            if s[p] == 10 || s[p] == 13 || s[p] == 35 {
                p = skip_flow_ws(s, p, end)
                if p >= end { return -1 }
            }
            if s[p] == 125 { p += 1; break }
            var kv: i64 = 0
            p = parse_flow_scalar(s, p, end, true, mut nums, mut kv)
            if p < 0 { return -1 }
            var koff: i64 = 0
            var klen: i64 = 0
            var k_ar: i64 = 0
            let kk = cfg_kind(kv)
            if kk == CFG_STR {
                koff = cfg_str_off(kv)
                klen = cfg_str_len(kv)
            } else if kk == CFG_STR_ESC {
                var arena = doc.arena
                let aoff = arena.len()
                unescape_into_bytes(s, cfg_str_off(kv), cfg_str_len(kv), cfg_str_style(kv), mut arena)
                koff = aoff
                klen = arena.len() - aoff
                k_ar = 1
            } else {
                let ks = if kk == CFG_BOOL { if (kv & 1) != 0 { "true" } else { "false" } }
                         else if kk == CFG_INT { str.from_i64(cfg_int_val(kv, nums)) }
                         else { "null" }
                var arena = doc.arena
                let aoff = arena.len()
                let ksl = str.len(ks)
                var ki: i64 = 0
                while ki < ksl { arena.push(ks[ki]); ki += 1 }
                koff = aoff
                klen = ksl
                k_ar = 1
            }
            while p < end && (s[p] == 32 || s[p] == 9) { p += 1 }
            if p < end && (s[p] == 10 || s[p] == 13 || s[p] == 35) { p = skip_flow_ws(s, p, end) }
            if p >= end || s[p] != 58 { return -1 }
            p += 1
            while p < end && (s[p] == 32 || s[p] == 9) { p += 1 }
            if p < end && (s[p] == 10 || s[p] == 13 || s[p] == 35) { p = skip_flow_ws(s, p, end) }
            if p >= end { return -1 }

            let direct_meta = if hint.likely(k_ar == 0 && klen < CFG_KEY_IN_ARENA && koff <= MASK28) { ((klen & 0xFF) << 28) | (koff & MASK28) } else { -1 }
            var val_nid: i64 = 0
            let vc = s[p]
            if vc == 44 || vc == 125 {
                if direct_meta >= 0 { val_nid = alloc_node_kv(mut nodes, direct_meta, CFG_NULL << 60) }
                else { val_nid = alloc_node(mut nodes, CFG_NULL << 60); node_set_key_long(doc, val_nid, koff, klen, k_ar) }
            } else if vc >= 49 && vc <= 57 {
                var uv: i64 = vc - 48
                var q = p + 1
                var digs: i64 = 1
                while q < end && digs < 18 {
                    let d = s[q] - 48
                    if d >= 0 && d <= 9 { uv = uv * 10 + d; q += 1; digs += 1 } else { break }
                }
                if hint.likely(q < end && (s[q] == 44 || s[q] == 125 || s[q] == 32 || s[q] == 9)) {
                    let vv = (CFG_INT << 60) | (uv & MASK59)
                    if direct_meta >= 0 { val_nid = alloc_node_kv(mut nodes, direct_meta, vv) }
                    else { val_nid = alloc_node(mut nodes, vv); node_set_key_long(doc, val_nid, koff, klen, k_ar) }
                    p = q
                } else {
                    p = parse_flow(doc, p, mut a_off, mut a_len, mut a_node, mut val_nid, depth + 1)
                    if p < 0 { return -1 }
                    node_set_key(doc, val_nid, koff, klen, k_ar)
                }
            } else if vc != 91 && vc != 123 && vc != 38 && vc != 42 && vc != 34 && vc != 39 {
                let st = p
                while p < end {
                    let c = s[p]
                    if c == 44 || c == 93 || c == 125 || c == 10 || c == 13 { break }
                    if c == 35 && p > st && (s[p - 1] == 32 || s[p - 1] == 9) { break }
                    p += 1
                }
                var ve = p
                while ve > st && (s[ve - 1] == 32 || s[ve - 1] == 9) { ve -= 1 }
                let vv = type_plain_scalar(s, st, ve - st, mut nums)
                if direct_meta >= 0 { val_nid = alloc_node_kv(mut nodes, direct_meta, vv) }
                else { val_nid = alloc_node(mut nodes, vv); node_set_key_long(doc, val_nid, koff, klen, k_ar) }
            } else {
                p = parse_flow(doc, p, mut a_off, mut a_len, mut a_node, mut val_nid, depth + 1)
                if p < 0 { return -1 }
                node_set_key(doc, val_nid, koff, klen, k_ar)
            }
            container_append(mut nodes, tbl, val_nid)
            if hint.likely(p < end && s[p] == 44) { p += 1; continue }
            if hint.likely(p < end && s[p] == 125) { p += 1; break }
            p = skip_flow_ws(s, p, end)
            if p >= end { return -1 }
            let nc = s[p]
            if nc == 44 { p += 1; continue }
            if nc == 125 { p += 1; break }
            return -1
        }
        out_nid = tbl
        return p
    }
    var sv: i64 = 0
    p = parse_flow_scalar(s, p, end, false, mut nums, mut sv)
    if p < 0 { return -1 }
    let nd = alloc_node(mut nodes, sv)
    if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, nd) }
    out_nid = nd
    p
}

// ---------------------------------------------------------------------------
// Literal (`|`) and Folded (`>`) Block Scalar Parser
// ---------------------------------------------------------------------------
fn parse_block_scalar(s: str, start: i64, end: i64, parent_indent: i64, mut arena: Bytes, mut out_val: i64) -> i64 {
    hint.assume(start >= 0)
    var p = start
    let folded = s[p] == 62
    p += 1
    var chomp: i64 = 0 // 0=clip, -1=strip, +1=keep
    var explicit_indent: i64 = 0
    while p < end && s[p] != 10 && s[p] != 13 && s[p] != 35 {
        let c = s[p]
        if c == 45 { chomp = -1; p += 1 }
        else if c == 43 { chomp = 1; p += 1 }
        else if c >= 49 && c <= 57 { explicit_indent = c - 48; p += 1 }
        else if c == 32 || c == 9 { p += 1 }
        else { return -1 }
    }
    p = scan_eol(s, p, end)
    if p < end && s[p] == 13 { p += 1 }
    if p < end && s[p] == 10 { p += 1 }

    var block_indent: i64 = -1
    if explicit_indent > 0 {
        block_indent = (if parent_indent < 0 { 0 } else { parent_indent }) + explicit_indent
    }

    var buf = Bytes.with_capacity(256)
    var trailing_nls: i64 = 0
    var have_content = false
    var prev_more_indented = false

    while p < end {
        let ls = p
        var sp: i64 = 0
        while p < end && s[p] == 32 { sp += 1; p += 1 }
        if p >= end || s[p] == 10 || s[p] == 13 {
            if p < end && s[p] == 13 { p += 1 }
            if p < end && s[p] == 10 { p += 1 }
            if block_indent >= 0 && sp > block_indent {
                var k: i64 = 0
                while k < trailing_nls { buf.push(10); k += 1 }
                trailing_nls = 0
                var si: i64 = 0
                while si < (sp - block_indent) { buf.push(32); si += 1 }
                buf.push(10)
                have_content = true
            } else {
                trailing_nls += 1
            }
            continue
        }
        if block_indent < 0 {
            if sp <= parent_indent { p = ls; break }
            block_indent = sp
        }
        if sp < block_indent { p = ls; break }
        let le = scan_eol(s, p, end)
        let content_start = ls + block_indent
        let clen = le - content_start
        let more_indented = sp > block_indent

        if have_content {
            if folded {
                if trailing_nls > 0 {
                    var k: i64 = 0
                    while k < trailing_nls { buf.push(10); k += 1 }
                } else if more_indented || prev_more_indented {
                    buf.push(10)
                } else {
                    buf.push(32)
                }
            } else {
                var k: i64 = 0
                while k <= trailing_nls { buf.push(10); k += 1 }
            }
        } else if trailing_nls > 0 {
            var k: i64 = 0
            while k < trailing_nls { buf.push(10); k += 1 }
        }
        trailing_nls = 0
        if clen > 0 {
            bytes_push_str_slice(mut buf, s, content_start, clen)
        }
        have_content = true
        prev_more_indented = more_indented
        p = le
        if p < end && s[p] == 13 { p += 1 }
        if p < end && s[p] == 10 { p += 1 }
    }

    if have_content {
        if chomp == 0 {
            buf.push(10)
        } else if chomp == 1 {
            var k: i64 = 0
            while k <= trailing_nls { buf.push(10); k += 1 }
        }
    } else if chomp == 1 && trailing_nls > 0 {
        var k: i64 = 0
        while k < trailing_nls { buf.push(10); k += 1 }
    }

    let aoff = arena.len()
    let blen = buf.len()
    if blen > 0 { arena.push_bytes(buf) }
    out_val = cfg_pack_str(CFG_STR, aoff, blen, 1, CFG_STYLE_PLAIN)
    p
}

// ---------------------------------------------------------------------------
// Document Query, Path Resolution, String Formatting & JSON Transcoder
// ---------------------------------------------------------------------------
fn container_len(nodes: Vec[CfgNode], nid: i64) -> i64 {
    if nid <= 0 || nid >= nodes.len() { return 0 }
    let v = nodes[nid].val
    let k = cfg_kind(v)
    if k != CFG_TABLE && k != CFG_ARRAY { return 0 }
    var cnt: i64 = 0
    var cur = cfg_first(v)
    while cur != 0 {
        cnt += 1
        cur = cfg_next(nodes[cur].meta)
    }
    cnt
}

fn array_at(nodes: Vec[CfgNode], arr_id: i64, idx: i64) -> i64 {
    if idx < 0 || arr_id <= 0 || arr_id >= nodes.len() { return 0 }
    let v = nodes[arr_id].val
    if cfg_kind(v) != CFG_ARRAY { return 0 }
    var cur = cfg_first(v)
    var i: i64 = 0
    while cur != 0 {
        if i == idx { return cur }
        cur = cfg_next(nodes[cur].meta)
        i += 1
    }
    0
}

fn resolve_path(doc: YamlDoc, path: str) -> i64 {
    let plen = str.len(path)
    if doc.valid == 0 || doc.nodes.len() <= 1 || plen == 0 || path[0] < 0 { return 0 }
    var cur: i64 = 1
    var pos: i64 = 0
    let nodes = doc.nodes
    while pos < plen {
        var dot = pos
        while dot < plen && path[dot] != 46 { dot += 1 }
        let slen = dot - pos
        let k = cfg_kind(nodes[cur].val)
        if k == CFG_TABLE {
            cur = table_lookup_lazy(doc, cur, path, pos, slen)
            if cur == 0 { return 0 }
        } else if k == CFG_ARRAY {
            if slen == 0 { return 0 }
            var idx: i64 = 0
            var i: i64 = 0
            while i < slen {
                let c = path[pos + i]
                if c < 48 || c > 57 { return 0 }
                idx = idx * 10 + (c - 48)
                i += 1
            }
            cur = array_at(nodes, cur, idx)
            if cur == 0 { return 0 }
        } else {
            return 0
        }
        if dot >= plen { break }
        pos = dot + 1
    }
    cur
}

fn node_to_str(doc: YamlDoc, nid: i64) -> str {
    let v = doc.nodes[nid].val
    let k = cfg_kind(v)
    if k == CFG_STR || k == CFG_DATETIME {
        let off = cfg_str_off(v)
        let len = cfg_str_len(v)
        if cfg_str_in_arena(v) != 0 {
            return doc.arena.slice_str(off, len)
        }
        return str.slice(doc.src, off, off + len)
    }
    if k == CFG_STR_ESC {
        let off = cfg_str_off(v)
        let len = cfg_str_len(v)
        var out = Bytes.with_capacity(len)
        unescape_into_bytes(doc.src, off, len, cfg_str_style(v), mut out)
        return out.to_str()
    }
    if k == CFG_INT { return str.from_i64(cfg_int_val(v, doc.nums)) }
    if k == CFG_FLOAT { return str.from_f64(math.f64_from_bits(doc.nums[v & MASK28]), -1) }
    if k == CFG_BOOL {
        if (v & 1) != 0 { return str.slice("true", 0, 4) }
        return str.slice("false", 0, 5)
    }
    str.slice("", 0, 0)
}

@inline
fn bytes_push_i64(mut out: Bytes, v0: i64) {
    if v0 == 0 { out.push(48); return }
    var v = v0
    if v < 0 {
        out.push(45)
        if v == -9223372036854775807 - 1 {
            out.push_str("9223372036854775808")
            return
        }
        v = 0 - v
    }
    let start = out.len()
    while v > 0 {
        let q = v / 10
        out.push(48 + (v - q * 10))
        v = q
    }
    var lo = start
    var hi = out.len() - 1
    while lo < hi {
        let t = out[lo]
        out[lo] = out[hi]
        out[hi] = t
        lo += 1
        hi -= 1
    }
}

@inline
fn bytes_push_str_slice(mut out: Bytes, s: str, off: i64, len: i64) {
    if len <= 0 { return }
    hint.assume(off >= 0)
    if hint.likely(len < 32) {
        var i: i64 = 0
        while i < len {
            out.push(s[off + i])
            i += 1
        }
        return
    }
    out.reserve(len)
    let base = out.len()
    out.set_len(base + len)
    var i: i64 = 0
    while i + 32 <= len {
        u8x32.load_str(s, off + i).store(mut out, base + i)
        i += 32
    }
    while i < len {
        out[base + i] = s[off + i]
        i += 1
    }
}

@inline
fn bytes_push_f64(mut out: Bytes, d: f64) {
    let r = math.f64_to_bits(d)
    if (r & 0x7FFFFFFFFFFFFFFF) == 0 {
        if r < 0 { out.push(45) }
        out.push(48)
        return
    }
    let neg = r < 0
    let ad = if neg { 0.0 - d } else { d }
    if hint.likely(ad >= 0.0001 && ad < 1000000000.0) {
        let si = (ad * 1000000.0 + 0.5) as i64
        if hint.likely(((si as f64) / 1000000.0) == ad) {
            if neg { out.push(45) }
            let whole = si / 1000000
            var frac = si - whole * 1000000
            bytes_push_i64(mut out, whole)
            if frac > 0 {
                out.push(46)
                var div: i64 = 100000
                while frac > 0 && div > 0 {
                    let dig = frac / div
                    out.push(48 + dig)
                    frac -= dig * div
                    div = div / 10
                }
            }
            return
        }
    }
    let fs = str.from_f64(d, -1)
    bytes_push_str_slice(mut out, fs, 0, str.len(fs))
}

@inline
fn emit_json_str_src(mut out: Bytes, s: str, off: i64, len: i64) {
    hint.assume(off >= 0)
    out.push(34)
    let end = off + len
    var p = off
    while p < end {
        let hit = scan_dq(s, p, end)
        if hit > p { bytes_push_str_slice(mut out, s, p, hit - p) }
        if hit >= end { break }
        let c = s[hit]
        if c == 34 { out.push(92); out.push(34) }
        else if c == 92 { out.push(92); out.push(92) }
        else if c == 8 { out.push(92); out.push(98) }
        else if c == 12 { out.push(92); out.push(102) }
        else if c == 10 { out.push(92); out.push(110) }
        else if c == 13 { out.push(92); out.push(114) }
        else if c == 9 { out.push(92); out.push(116) }
        else {
            out.push_str("\\u00")
            let hi = (c >> 4) & 0xF
            let lo = c & 0xF
            out.push(if hi < 10 { 48 + hi } else { 87 + hi })
            out.push(if lo < 10 { 48 + lo } else { 87 + lo })
        }
        p = hit + 1
    }
    out.push(34)
}

fn emit_json_str_bytes(mut out: Bytes, b: Bytes, off: i64, len: i64) {
    out.push(34)
    var i: i64 = 0
    while i < len {
        let c = b[off + i]
        if c == 34 { out.push(92); out.push(34) }
        else if c == 92 { out.push(92); out.push(92) }
        else if c == 8 { out.push(92); out.push(98) }
        else if c == 12 { out.push(92); out.push(102) }
        else if c == 10 { out.push(92); out.push(110) }
        else if c == 13 { out.push(92); out.push(114) }
        else if c == 9 { out.push(92); out.push(116) }
        else if c < 32 {
            out.push_str("\\u00")
            let hi = (c >> 4) & 0xF
            let lo = c & 0xF
            out.push(if hi < 10 { 48 + hi } else { 87 + hi })
            out.push(if lo < 10 { 48 + lo } else { 87 + lo })
        } else {
            out.push(c)
        }
        i += 1
    }
    out.push(34)
}

fn node_to_json_rec(doc: YamlDoc, nid: i64, mut out: Bytes, depth: i64) {
    let nodes = doc.nodes
    if nid <= 0 || nid >= nodes.len() || depth > 128 {
        out.push_str("null")
        return
    }
    let s = doc.src
    if doc.src_len > 0 && s[0] < 0 { return }
    let v = nodes[nid].val
    let k = cfg_kind(v)
    if k == CFG_NULL {
        out.push_str("null")
    } else if k == CFG_BOOL {
        if (v & 1) != 0 {
            out.push(116); out.push(114); out.push(117); out.push(101)
        } else {
            out.push(102); out.push(97); out.push(108); out.push(115); out.push(101)
        }
    } else if k == CFG_INT {
        bytes_push_i64(mut out, cfg_int_val(v, doc.nums))
    } else if k == CFG_FLOAT {
        let fb = doc.nums[v & MASK28]
        if (fb & F64_POS_INF) == F64_POS_INF {
            out.push_str("null")
        } else {
            bytes_push_f64(mut out, math.f64_from_bits(fb))
        }
    } else if k == CFG_STR || k == CFG_DATETIME {
        if cfg_str_in_arena(v) != 0 {
            emit_json_str_bytes(mut out, doc.arena, cfg_str_off(v), cfg_str_len(v))
        } else {
            emit_json_str_src(mut out, s, cfg_str_off(v), cfg_str_len(v))
        }
    } else if k == CFG_STR_ESC {
        var u = Bytes.with_capacity(cfg_str_len(v))
        unescape_into_bytes(s, cfg_str_off(v), cfg_str_len(v), cfg_str_style(v), mut u)
        emit_json_str_bytes(mut out, u, 0, u.len())
    } else if k == CFG_ARRAY {
        out.push(91)
        var cur = cfg_first(v)
        var first = true
        while cur != 0 {
            if !first { out.push(44) }
            first = false
            node_to_json_rec(doc, cur, mut out, depth + 1)
            cur = cfg_next(nodes[cur].meta)
        }
        out.push(93)
    } else if k == CFG_TABLE {
        out.push(123)
        var cur = cfg_first(v)
        var first = true
        while cur != 0 {
            if !first { out.push(44) }
            first = false
            let m = nodes[cur].meta
            let raw_kl = cfg_key_len_raw(m)
            if hint.likely(raw_kl < CFG_KEY_IN_ARENA) {
                emit_json_str_src(mut out, s, cfg_key_off(m), raw_kl)
            } else {
                let e = doc.nums[cfg_key_off(m)]
                if cfg_seg_arena(e) != 0 {
                    emit_json_str_bytes(mut out, doc.arena, cfg_seg_off(e), cfg_seg_len(e))
                } else {
                    emit_json_str_src(mut out, s, cfg_seg_off(e), cfg_seg_len(e))
                }
            }
            out.push(58)
            node_to_json_rec(doc, cur, mut out, depth + 1)
            cur = cfg_next(m)
        }
        out.push(125)
    }
}

// ---------------------------------------------------------------------------
// Public `YamlDoc` Struct & Methods (RAII-freed automatically at scope exit)
// ---------------------------------------------------------------------------

/// Parsed zero-copy 16-byte flat-node YAML 1.2 document (RAII-freed at scope exit).
pub struct YamlDoc {
    src: str,
    src_len: i64,
    nodes: Vec[CfgNode],
    nums: Vec,
    arena: Bytes,
    ht: Vec,
    valid: i64,
}

impl YamlDoc {
    /// Parses YAML 1.2 string `s` into a zero-copy flat-node `YamlDoc`.
    @hot
    pub fn parse(s: str) -> YamlDoc {
        let end = str.len(s)
        var p: i64 = 0
        let cap = (end / 12) + 64
        var doc = YamlDoc {
            src: s,
            src_len: end,
            nodes: Vec[CfgNode].with_capacity(cap),
            nums: Vec.new(),
            arena: Bytes.new(),
            ht: Vec.new(),
            valid: 0,
        }
        var nodes = doc.nodes
        var nums = doc.nums
        var arena = doc.arena

        // Node 0 = null sentinel; Node 1 = root value
        let _ = alloc_node(mut nodes, 0)
        let root = alloc_node(mut nodes, CFG_NULL << 60)
        if end == 0 {
            doc.valid = 1
            return doc
        }
        if s[0] < 0 { return doc }
        if end >= 3 && s[0] == 0xEF && s[1] == 0xBB && s[2] == 0xBF { p = 3 }

        var a_off = Vec.new()
        var a_len = Vec.new()
        var a_node = Vec.new()
        var stk = Vec.with_capacity(16)

        var pending_node: i64 = root
        var pending_indent: i64 = -1
        var have_root = false
        var failed = false

        var sp: i64 = 0
        var top_node: i64 = 0
        var top_indent: i64 = -1
        var top_kind: i64 = 0

        while p < end {
            hint.assume(p >= 0)
            let ls = p
            var indent: i64 = 0
            while p < end && s[p] == 32 { indent += 1; p += 1 }
            if hint.unlikely(p < end && s[p] == 9) {
                let tp = skip_hws(s, p, end)
                if tp < end && s[tp] != 10 && s[tp] != 13 && s[tp] != 35 { failed = true; break }
                p = tp
            }
            if p >= end { break }
            let c0 = s[p]
            if c0 == 10 { p += 1; continue }
            if c0 == 13 { p += 1; if p < end && s[p] == 10 { p += 1 }; continue }
            if c0 == 35 {
                p = scan_eol(s, p + 1, end)
                if p < end && s[p] == 13 { p += 1 }
                if p < end && s[p] == 10 { p += 1 }
                continue
            }

            // Document directives & markers at column 0
            if indent == 0 {
                if c0 == 37 && !have_root {
                    p = scan_eol(s, p + 1, end)
                    if p < end && s[p] == 13 { p += 1 }
                    if p < end && s[p] == 10 { p += 1 }
                    continue
                }
                if c0 == 45 && p + 3 <= end && s[p + 1] == 45 && s[p + 2] == 45 &&
                   (p + 3 == end || s[p + 3] == 32 || s[p + 3] == 9 || s[p + 3] == 10 || s[p + 3] == 13)
                {
                    if have_root { break }
                    p = skip_hws(s, p + 3, end)
                    if p < end && s[p] != 10 && s[p] != 13 && s[p] != 35 {
                        let nc = s[p]
                        if nc == 123 || nc == 91 {
                            var fn_id: i64 = 0
                            p = parse_flow(doc, p, mut a_off, mut a_len, mut a_node, mut fn_id, 0)
                            if p < 0 { failed = true; break }
                            nodes[root].val = nodes[fn_id].val
                            have_root = true
                        } else {
                            let le0 = scan_eol(s, p, end)
                            let ve0 = strip_inline_comment(s, p, le0)
                            var rv: i64 = 0
                            if nc == 34 {
                                if parse_dq_str(s, p, le0, mut rv) < 0 { failed = true; break }
                            } else if nc == 39 {
                                if parse_sq_str(s, p, le0, mut rv) < 0 { failed = true; break }
                            } else {
                                rv = type_plain_scalar(s, p, ve0 - p, mut nums)
                            }
                            nodes[root].val = rv
                            have_root = true
                            p = le0
                        }
                        if p < end && s[p] == 13 { p += 1 }
                        if p < end && s[p] == 10 { p += 1 }
                        continue
                    }
                    p = scan_eol(s, p, end)
                    if p < end && s[p] == 13 { p += 1 }
                    if p < end && s[p] == 10 { p += 1 }
                    continue
                }
                if c0 == 46 && p + 3 <= end && s[p + 1] == 46 && s[p + 2] == 46 &&
                   (p + 3 == end || s[p + 3] == 32 || s[p + 3] == 9 || s[p + 3] == 10 || s[p + 3] == 13)
                {
                    break
                }
            }

            // Fast 1-level unwind when stepping back to a sibling table key (`  node_N:\n`)
            if hint.unlikely(have_root && sp >= 2 && top_kind == CFG_TABLE && indent < top_indent && pending_node == 0) {
                let prev_fr = stk[sp - 2]
                let prev_ind = bits.lshr(prev_fr, 32) & 0xFFFFFF
                let prev_kind = bits.lshr(prev_fr, 60)
                if indent == prev_ind {
                    if prev_kind == CFG_TABLE && c0 != 45 {
                        let _ = stk.pop()
                        sp -= 1
                        top_node = prev_fr & 0xFFFFFFFF
                        top_indent = prev_ind
                        top_kind = CFG_TABLE
                    } else if prev_kind == CFG_ARRAY && c0 == 45 && p + 1 < end && s[p + 1] == 32 {
                        // ULTRA-FAST COMPACT SEQUENCE-MAP ITEM (`  - key: value\n`)!
                        var kp = p + 2
                        while kp < end && s[kp] == 32 { kp += 1 }
                        if kp < end {
                            let kc = s[kp]
                            if kc != 45 && kc != 34 && kc != 39 && kc != 123 && kc != 91 && kc != 124 && kc != 62 && kc != 60 && kc != 38 && kc != 42 && kc != 10 && kc != 13 && kc != 35 {
                                let colon = scan_yaml_line(s, kp, end)
                                if hint.likely(colon < end && s[colon] == 58 && (colon + 1 >= end || s[colon + 1] == 32 || s[colon + 1] == 9)) {
                                    var ke = colon
                                    while ke > kp && (s[ke - 1] == 32 || s[ke - 1] == 9) { ke -= 1 }
                                    let k_off = kp
                                    let k_len = ke - kp
                                    var vp = colon + 1
                                    while vp < end && (s[vp] == 32 || s[vp] == 9) { vp += 1 }
                                    if hint.likely(vp < end) {
                                        let vc = s[vp]
                                        if hint.likely(vc != 10 && vc != 13 && vc != 35 && vc != 38 && vc != 42 && vc != 124 && vc != 62 && vc != 91 && vc != 123 && vc != 39 && vc != 34) {
                                            let arr_node = prev_fr & 0xFFFFFFFF
                                            let item_ind = kp - ls
                                            let item_tbl = alloc_node(mut nodes, cfg_pack_cont(CFG_TABLE, 0, 0, 0))
                                            container_append(mut nodes, arr_node, item_tbl)
                                            // Replace top frame in-place (0 pop + 0 push!)
                                            stk[sp - 1] = pack_frame(item_tbl, item_ind, CFG_TABLE)
                                            top_node = item_tbl
                                            top_indent = item_ind
                                            top_kind = CFG_TABLE

                                            let le2 = scan_eol(s, vp, end)
                                            let ve2 = strip_inline_comment(s, vp, le2)
                                            let sv = type_plain_scalar(s, vp, ve2 - vp, mut nums)
                                            let child = if hint.likely(k_len < CFG_KEY_IN_ARENA && k_off <= MASK28) {
                                                alloc_node_kv(mut nodes, ((k_len & 0xFF) << 28) | (k_off & MASK28), sv)
                                            } else {
                                                let ch = alloc_node(mut nodes, sv)
                                                node_set_key_long(doc, ch, k_off, k_len, 0)
                                                ch
                                            }
                                            container_append(mut nodes, item_tbl, child)
                                            p = le2
                                            if p < end && s[p] == 13 { p += 1 }
                                            if p < end && s[p] == 10 { p += 1 }
                                            continue
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ULTRA-FAST FUSED SINGLE-PASS BLOCK MAPPING LINE (`  key: value\n` & `  key:\n`)
            if hint.likely(have_root && sp > 0 && top_kind == CFG_TABLE &&
                           indent == top_indent && pending_node == 0 &&
                           c0 != 45 && c0 != 34 && c0 != 39 && c0 != 123 && c0 != 91 &&
                           c0 != 124 && c0 != 62 && c0 != 60)
            {
                let colon = scan_yaml_line(s, p, end)
                if hint.likely(colon < end && s[colon] == 58 &&
                               (colon + 1 >= end || s[colon + 1] == 32 || s[colon + 1] == 9 ||
                                s[colon + 1] == 10 || s[colon + 1] == 13))
                {
                    var ke = colon
                    while ke > p && (s[ke - 1] == 32 || s[ke - 1] == 9) { ke -= 1 }
                    let k_off = p
                    let k_len = ke - p
                    let direct_meta = if hint.likely(k_len < CFG_KEY_IN_ARENA && k_off <= MASK28) { ((k_len & 0xFF) << 28) | (k_off & MASK28) } else { -1 }
                    var vp = colon + 1
                    while vp < end && (s[vp] == 32 || s[vp] == 9) { vp += 1 }
                    if hint.likely(vp < end) {
                        let vc = s[vp]
                        if vc == 10 {
                            // Fast nested table/sequence header (`  node_N:\n`)!
                            let child = if direct_meta >= 0 { alloc_node_kv(mut nodes, direct_meta, CFG_NULL << 60) }
                                        else { let ch = alloc_node(mut nodes, CFG_NULL << 60); node_set_key_long(doc, ch, k_off, k_len, 0); ch }
                            container_append(mut nodes, top_node, child)
                            pending_node = child
                            pending_indent = indent
                            p = vp + 1
                            continue
                        }
                        if hint.likely(vc != 13 && vc != 35 && vc != 38 && vc != 42 && vc != 124 && vc != 62) {
                            if vc == 34 {
                                var sv: i64 = 0
                                let after = parse_dq_str(s, vp, end, mut sv)
                                if hint.likely(after >= 0) {
                                    let child = if direct_meta >= 0 { alloc_node_kv(mut nodes, direct_meta, sv) }
                                                else { let ch = alloc_node(mut nodes, sv); node_set_key_long(doc, ch, k_off, k_len, 0); ch }
                                    container_append(mut nodes, top_node, child)
                                    p = after
                                    if hint.likely(p < end && s[p] == 10) { p += 1; continue }
                                    while p < end && (s[p] == 32 || s[p] == 9) { p += 1 }
                                    if p < end && s[p] == 35 { p = scan_eol(s, p + 1, end) }
                                    if p < end && s[p] == 13 { p += 1 }
                                    if p < end && s[p] == 10 { p += 1 }
                                    continue
                                }
                            } else if vc == 91 || vc == 123 {
                                var fn_id: i64 = 0
                                let after = parse_flow(doc, vp, mut a_off, mut a_len, mut a_node, mut fn_id, 0)
                                if hint.likely(after >= 0) {
                                    node_set_key(doc, fn_id, k_off, k_len, 0)
                                    container_append(mut nodes, top_node, fn_id)
                                    p = after
                                    if hint.likely(p < end && s[p] == 10) { p += 1; continue }
                                    while p < end && (s[p] == 32 || s[p] == 9) { p += 1 }
                                    if p < end && s[p] == 35 { p = scan_eol(s, p + 1, end) }
                                    if p < end && s[p] == 13 { p += 1 }
                                    if p < end && s[p] == 10 { p += 1 }
                                    continue
                                }
                            } else if vc != 39 {
                                if vc >= 49 && vc <= 57 {
                                    var uv: i64 = vc - 48
                                    var q = vp + 1
                                    var digs: i64 = 1
                                    while q < end && digs < 18 {
                                        let d = s[q] - 48
                                        if d >= 0 && d <= 9 {
                                            uv = uv * 10 + d
                                            q += 1
                                            digs += 1
                                        } else {
                                            break
                                        }
                                    }
                                    if hint.likely(q < end && s[q] == 10) {
                                        let vv = (CFG_INT << 60) | (uv & MASK59)
                                        let child = if direct_meta >= 0 { alloc_node_kv(mut nodes, direct_meta, vv) }
                                                    else { let ch = alloc_node(mut nodes, vv); node_set_key_long(doc, ch, k_off, k_len, 0); ch }
                                        container_append(mut nodes, top_node, child)
                                        p = q + 1
                                        continue
                                    } else if q < end && s[q] == 46 && q + 1 < end && s[q + 1] >= 48 && s[q + 1] <= 57 {
                                        var fdigs: i64 = 0
                                        var mant = uv
                                        var fq = q + 1
                                        while fq < end && digs + fdigs < 18 {
                                            let d = s[fq] - 48
                                            if d >= 0 && d <= 9 { mant = mant * 10 + d; fq += 1; fdigs += 1 } else { break }
                                        }
                                        if hint.likely(fdigs > 0 && fdigs <= 18 && fq < end && s[fq] == 10) {
                                            let fv = (mant as f64) / pow10_exact(fdigs)
                                            let vv = cfg_pack_float_bits(mut nums, math.f64_to_bits(fv))
                                            let child = if direct_meta >= 0 { alloc_node_kv(mut nodes, direct_meta, vv) }
                                                        else { let ch = alloc_node(mut nodes, vv); node_set_key_long(doc, ch, k_off, k_len, 0); ch }
                                            container_append(mut nodes, top_node, child)
                                            p = fq + 1
                                            continue
                                        }
                                    }
                                }
                                let le2 = scan_eol(s, vp, end)
                                let ve2 = strip_inline_comment(s, vp, le2)
                                let sv = type_plain_scalar(s, vp, ve2 - vp, mut nums)
                                let child = if direct_meta >= 0 { alloc_node_kv(mut nodes, direct_meta, sv) }
                                            else { let ch = alloc_node(mut nodes, sv); node_set_key_long(doc, ch, k_off, k_len, 0); ch }
                                container_append(mut nodes, top_node, child)
                                p = le2
                                if p < end && s[p] == 13 { p += 1 }
                                if p < end && s[p] == 10 { p += 1 }
                                continue
                            }
                        }
                    }
                }
            }

            // General block line parser
            var cur_col = indent
            let le = scan_eol(s, p, end)
            var next_line = le
            if next_line < end {
                if s[next_line] == 13 { next_line += 1; if next_line < end && s[next_line] == 10 { next_line += 1 } }
                else if s[next_line] == 10 { next_line += 1 }
            }

            while true {
                let pc = s[p]
                let is_seq_dash = (pc == 45 && (p + 1 >= le || s[p + 1] == 32 || s[p + 1] == 9))

                while sp > 0 && cur_col < top_indent {
                    let _ = stk.pop()
                    sp -= 1
                    if sp > 0 {
                        let fr = stk[sp - 1]
                        top_node = fr & 0xFFFFFFFF
                        top_indent = bits.lshr(fr, 32) & 0xFFFFFF
                        top_kind = bits.lshr(fr, 60)
                    } else {
                        top_node = 0; top_indent = -1; top_kind = 0
                    }
                }
                if sp > 0 && cur_col == top_indent && top_kind == CFG_ARRAY && !is_seq_dash {
                    let _ = stk.pop()
                    sp -= 1
                    if sp > 0 {
                        let fr = stk[sp - 1]
                        top_node = fr & 0xFFFFFFFF
                        top_indent = bits.lshr(fr, 32) & 0xFFFFFF
                        top_kind = bits.lshr(fr, 60)
                    } else {
                        top_node = 0; top_indent = -1; top_kind = 0
                    }
                }

                var use_pending = false
                if pending_node != 0 {
                    if cur_col > pending_indent || (cur_col == pending_indent && is_seq_dash) {
                        use_pending = true
                    } else {
                        pending_node = 0
                        pending_indent = -1
                    }
                }

                if !have_root && !is_seq_dash && (pc == 123 || pc == 91) {
                    var fn_id: i64 = 0
                    p = parse_flow(doc, p, mut a_off, mut a_len, mut a_node, mut fn_id, 0)
                    if p < 0 { failed = true; break }
                    nodes[root].val = nodes[fn_id].val
                    have_root = true
                    p = skip_hws(s, p, end)
                    if p < end && s[p] == 35 { p = scan_eol(s, p + 1, end) }
                    if p < end && s[p] == 13 { p += 1 }
                    if p < end && s[p] == 10 { p += 1 }
                    break
                }

                if is_seq_dash {
                    var arr_node: i64 = 0
                    if use_pending {
                        arr_node = pending_node
                        nodes[arr_node].val = cfg_pack_cont(CFG_ARRAY, 0, 0, 0)
                        pending_node = 0
                        pending_indent = -1
                        if sp >= 256 { failed = true; break }
                        stk.push(pack_frame(arr_node, cur_col, CFG_ARRAY))
                        sp += 1
                        top_node = arr_node; top_indent = cur_col; top_kind = CFG_ARRAY
                        have_root = true
                    } else if sp > 0 && top_kind == CFG_ARRAY && top_indent == cur_col {
                        arr_node = top_node
                    } else {
                        failed = true
                        break
                    }

                    p += 1
                    p = skip_hws(s, p, le)
                    var item_col = p - ls

                    var anch_off: i64 = -1
                    var anch_len: i64 = 0
                    if p < le && s[p] == 38 {
                        p += 1
                        anch_off = p
                        while p < le && s[p] != 32 && s[p] != 9 { p += 1 }
                        anch_len = p - anch_off
                        p = skip_hws(s, p, le)
                        item_col = p - ls
                    }

                    if p >= le || s[p] == 35 {
                        let item = alloc_node(mut nodes, CFG_NULL << 60)
                        if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, item) }
                        container_append(mut nodes, arr_node, item)
                        pending_node = item
                        pending_indent = cur_col
                        p = next_line
                        break
                    }
                    let ic = s[p]
                    if ic == 123 || ic == 91 {
                        var fn_id: i64 = 0
                        p = parse_flow(doc, p, mut a_off, mut a_len, mut a_node, mut fn_id, 0)
                        if p < 0 { failed = true; break }
                        if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, fn_id) }
                        container_append(mut nodes, arr_node, fn_id)
                        p = skip_hws(s, p, end)
                        if p < end && s[p] == 35 { p = scan_eol(s, p + 1, end) }
                        if p < end && s[p] == 13 { p += 1 }
                        if p < end && s[p] == 10 { p += 1 }
                        break
                    }
                    if ic == 124 || ic == 62 {
                        var bv: i64 = 0
                        p = parse_block_scalar(s, p, end, cur_col, mut arena, mut bv)
                        if p < 0 { failed = true; break }
                        let item = alloc_node(mut nodes, bv)
                        if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, item) }
                        container_append(mut nodes, arr_node, item)
                        break
                    }
                    if ic == 42 {
                        p += 1
                        let al = p
                        while p < le && s[p] != 32 && s[p] != 9 && s[p] != 35 { p += 1 }
                        let ref_id = find_anchor(s, a_off, a_len, a_node, al, p - al)
                        let cl = clone_node(mut nodes, ref_id, 0)
                        if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, cl) }
                        container_append(mut nodes, arr_node, cl)
                        p = next_line
                        break
                    }
                    if (ic == 45 && (p + 1 >= le || s[p + 1] == 32 || s[p + 1] == 9)) || find_map_colon(s, p, le) >= 0 {
                        let item = alloc_node(mut nodes, CFG_NULL << 60)
                        if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, item) }
                        container_append(mut nodes, arr_node, item)
                        pending_node = item
                        pending_indent = cur_col
                        cur_col = item_col
                        continue
                    }
                    var sv: i64 = 0
                    if ic == 34 {
                        if parse_dq_str(s, p, le, mut sv) < 0 { failed = true; break }
                    } else if ic == 39 {
                        if parse_sq_str(s, p, le, mut sv) < 0 { failed = true; break }
                    } else {
                        let ve = strip_inline_comment(s, p, le)
                        sv = type_plain_scalar(s, p, ve - p, mut nums)
                    }
                    let item = alloc_node(mut nodes, sv)
                    if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, item) }
                    container_append(mut nodes, arr_node, item)
                    p = next_line
                    break
                }

                // Block mapping entry: `key: value`
                let colon = find_map_colon(s, p, le)
                if colon >= 0 {
                    var tbl_node: i64 = 0
                    if use_pending {
                        tbl_node = pending_node
                        nodes[tbl_node].val = cfg_pack_cont(CFG_TABLE, 0, 0, 0)
                        pending_node = 0
                        pending_indent = -1
                        if sp >= 256 { failed = true; break }
                        stk.push(pack_frame(tbl_node, cur_col, CFG_TABLE))
                        sp += 1
                        top_node = tbl_node; top_indent = cur_col; top_kind = CFG_TABLE
                        have_root = true
                    } else if sp > 0 && top_kind == CFG_TABLE && top_indent == cur_col {
                        tbl_node = top_node
                    } else {
                        failed = true
                        break
                    }

                    var k_off: i64 = 0
                    var k_len: i64 = 0
                    var k_ar: i64 = 0
                    if pc == 34 || pc == 39 {
                        var kv: i64 = 0
                        let kp_end = if pc == 34 { parse_dq_str(s, p, colon, mut kv) } else { parse_sq_str(s, p, colon, mut kv) }
                        if kp_end < 0 { failed = true; break }
                        if cfg_kind(kv) == CFG_STR {
                            k_off = cfg_str_off(kv)
                            k_len = cfg_str_len(kv)
                        } else {
                            let roff = cfg_str_off(kv)
                            let rlen = cfg_str_len(kv)
                            let aoff = arena.len()
                            unescape_into_bytes(s, roff, rlen, cfg_str_style(kv), mut arena)
                            k_off = aoff
                            k_len = arena.len() - aoff
                            k_ar = 1
                        }
                    } else {
                        var ke = colon
                        while ke > p && (s[ke - 1] == 32 || s[ke - 1] == 9) { ke -= 1 }
                        k_off = p
                        k_len = ke - p
                    }

                    let is_merge_key = (k_ar == 0 && k_len == 2 && s[k_off] == 60 && s[k_off + 1] == 60)
                    var vp = skip_hws(s, colon + 1, le)

                    var anch_off: i64 = -1
                    var anch_len: i64 = 0
                    if vp < le && s[vp] == 38 {
                        vp += 1
                        anch_off = vp
                        while vp < le && s[vp] != 32 && s[vp] != 9 { vp += 1 }
                        anch_len = vp - anch_off
                        vp = skip_hws(s, vp, le)
                    }

                    if vp >= le || s[vp] == 35 {
                        let child = alloc_node(mut nodes, CFG_NULL << 60)
                        node_set_key(doc, child, k_off, k_len, k_ar)
                        container_append(mut nodes, tbl_node, child)
                        if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, child) }
                        pending_node = child
                        pending_indent = cur_col
                        p = next_line
                        break
                    }
                    let vc = s[vp]
                    if vc == 123 || vc == 91 {
                        var fn_id: i64 = 0
                        p = parse_flow(doc, vp, mut a_off, mut a_len, mut a_node, mut fn_id, 0)
                        if p < 0 { failed = true; break }
                        if is_merge_key && cfg_kind(nodes[fn_id].val) == CFG_ARRAY {
                            var c = cfg_first(nodes[fn_id].val)
                            while c != 0 {
                                merge_into_table(doc, tbl_node, c)
                                c = cfg_next(nodes[c].meta)
                            }
                        } else {
                            if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, fn_id) }
                            node_set_key(doc, fn_id, k_off, k_len, k_ar)
                            container_append(mut nodes, tbl_node, fn_id)
                        }
                        p = skip_hws(s, p, end)
                        if p < end && s[p] == 35 { p = scan_eol(s, p + 1, end) }
                        if p < end && s[p] == 13 { p += 1 }
                        if p < end && s[p] == 10 { p += 1 }
                        break
                    }
                    if vc == 124 || vc == 62 {
                        var bv: i64 = 0
                        p = parse_block_scalar(s, vp, end, cur_col, mut arena, mut bv)
                        if p < 0 { failed = true; break }
                        let child = alloc_node(mut nodes, bv)
                        if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, child) }
                        node_set_key(doc, child, k_off, k_len, k_ar)
                        container_append(mut nodes, tbl_node, child)
                        break
                    }
                    if vc == 42 {
                        vp += 1
                        let al = vp
                        while vp < le && s[vp] != 32 && s[vp] != 9 && s[vp] != 35 { vp += 1 }
                        let ref_id = find_anchor(s, a_off, a_len, a_node, al, vp - al)
                        if is_merge_key {
                            merge_into_table(doc, tbl_node, ref_id)
                        } else {
                            let cl = clone_node(mut nodes, ref_id, 0)
                            if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, cl) }
                            node_set_key(doc, cl, k_off, k_len, k_ar)
                            container_append(mut nodes, tbl_node, cl)
                        }
                        p = next_line
                        break
                    }
                    var sv: i64 = 0
                    if vc == 34 {
                        if parse_dq_str(s, vp, le, mut sv) < 0 { failed = true; break }
                    } else if vc == 39 {
                        if parse_sq_str(s, vp, le, mut sv) < 0 { failed = true; break }
                    } else {
                        let ve = strip_inline_comment(s, vp, le)
                        sv = type_plain_scalar(s, vp, ve - vp, mut nums)
                    }
                    let child = alloc_node(mut nodes, sv)
                    if anch_off >= 0 { reg_anchor(s, mut a_off, mut a_len, mut a_node, anch_off, anch_len, child) }
                    node_set_key(doc, child, k_off, k_len, k_ar)
                    container_append(mut nodes, tbl_node, child)
                    p = next_line
                    break
                }

                // Bare root scalar document
                if !have_root {
                    var sv: i64 = 0
                    if pc == 34 {
                        if parse_dq_str(s, p, le, mut sv) < 0 { failed = true; break }
                    } else if pc == 39 {
                        if parse_sq_str(s, p, le, mut sv) < 0 { failed = true; break }
                    } else if pc == 124 || pc == 62 {
                        p = parse_block_scalar(s, p, end, -1, mut arena, mut sv)
                        if p < 0 { failed = true; break }
                        nodes[root].val = sv
                        have_root = true
                        break
                    } else {
                        let ve = strip_inline_comment(s, p, le)
                        sv = type_plain_scalar(s, p, ve - p, mut nums)
                    }
                    nodes[root].val = sv
                    have_root = true
                    p = next_line
                    break
                }
                failed = true
                break
            }
            if failed { break }
        }

        if !failed { doc.valid = 1 }
        doc
    }

    pub fn __drop(mut self) {
        __rt.bytes_free(self.nodes)
        __rt.vec_free(self.nums)
        __rt.bytes_free(self.arena)
        __rt.vec_free(self.ht)
    }

    /// Returns `true` if `s` parsed as valid YAML 1.2.
    pub fn is_valid(self) -> bool { self.valid != 0 }

    /// Returns the kind tag of the root value (`0=null, 1=bool, 2=int, 3=float, 4/5=str, 7=seq, 8=map`, or `-1`).
    pub fn root_kind(self) -> i64 {
        if self.valid == 0 || self.nodes.len() <= 1 { return -1 }
        cfg_kind(self.nodes[1].val)
    }

    /// Returns the number of entries in a root mapping or elements in a root sequence.
    pub fn len(self) -> i64 {
        if self.valid == 0 || self.nodes.len() <= 1 { return 0 }
        container_len(self.nodes, 1)
    }

    /// Returns total number of parsed nodes in the document arena.
    pub fn count_nodes(self) -> i64 {
        if self.valid == 0 || self.nodes.len() <= 1 { return 0 }
        self.nodes.len() - 1
    }

    /// Returns `true` if the root mapping contains `key`.
    pub fn has_key(self, key: str) -> bool {
        if self.valid == 0 || self.nodes.len() <= 1 || cfg_kind(self.nodes[1].val) != CFG_TABLE { return false }
        table_lookup_lazy(self, 1, key, 0, str.len(key)) != 0
    }

    /// Returns unescaped string (or formatted scalar) for top-level `key`, or `""`.
    pub fn get_str(self, key: str) -> str {
        if self.valid == 0 || self.nodes.len() <= 1 || cfg_kind(self.nodes[1].val) != CFG_TABLE {
            return str.slice("", 0, 0)
        }
        let nid = table_lookup_lazy(self, 1, key, 0, str.len(key))
        if nid == 0 { return str.slice("", 0, 0) }
        node_to_str(self, nid)
    }

    /// Returns integer value for top-level `key` (or `0`).
    pub fn get_i64(self, key: str) -> i64 {
        if self.valid == 0 || self.nodes.len() <= 1 || cfg_kind(self.nodes[1].val) != CFG_TABLE { return 0 }
        let nid = table_lookup_lazy(self, 1, key, 0, str.len(key))
        if nid == 0 { return 0 }
        let v = self.nodes[nid].val
        let k = cfg_kind(v)
        if k == CFG_INT { return cfg_int_val(v, self.nums) }
        if k == CFG_BOOL { return v & 1 }
        if k == CFG_FLOAT { return math.f64_from_bits(self.nums[v & MASK28]) as i64 }
        0
    }

    /// Returns floating-point value for top-level `key` (or `0.0`).
    pub fn get_f64(self, key: str) -> f64 {
        if self.valid == 0 || self.nodes.len() <= 1 || cfg_kind(self.nodes[1].val) != CFG_TABLE { return 0.0 }
        let nid = table_lookup_lazy(self, 1, key, 0, str.len(key))
        if nid == 0 { return 0.0 }
        let v = self.nodes[nid].val
        let k = cfg_kind(v)
        if k == CFG_FLOAT { return math.f64_from_bits(self.nums[v & MASK28]) }
        if k == CFG_INT { return cfg_int_val(v, self.nums) as f64 }
        0.0
    }

    /// Returns boolean value for top-level `key`.
    pub fn get_bool(self, key: str) -> bool {
        if self.valid == 0 || self.nodes.len() <= 1 || cfg_kind(self.nodes[1].val) != CFG_TABLE { return false }
        let nid = table_lookup_lazy(self, 1, key, 0, str.len(key))
        if nid == 0 { return false }
        let v = self.nodes[nid].val
        cfg_kind(v) == CFG_BOOL && (v & 1) != 0
    }

    /// Returns `true` if dotted/indexed path (e.g. `"spec.containers.0.image"`) exists.
    pub fn has_path(self, path: str) -> bool {
        resolve_path(self, path) != 0
    }

    /// Resolves dotted/indexed path as a string, or `""`.
    pub fn get_path(self, path: str) -> str {
        let nid = resolve_path(self, path)
        if nid == 0 { return str.slice("", 0, 0) }
        node_to_str(self, nid)
    }

    /// Resolves dotted/indexed path as an `i64`, or `0`.
    pub fn get_path_i64(self, path: str) -> i64 {
        let nid = resolve_path(self, path)
        if nid == 0 { return 0 }
        let v = self.nodes[nid].val
        let k = cfg_kind(v)
        if k == CFG_INT { return cfg_int_val(v, self.nums) }
        if k == CFG_BOOL { return v & 1 }
        if k == CFG_FLOAT { return math.f64_from_bits(self.nums[v & MASK28]) as i64 }
        0
    }

    /// Resolves dotted/indexed path as an `f64`, or `0.0`.
    pub fn get_path_f64(self, path: str) -> f64 {
        let nid = resolve_path(self, path)
        if nid == 0 { return 0.0 }
        let v = self.nodes[nid].val
        let k = cfg_kind(v)
        if k == CFG_FLOAT { return math.f64_from_bits(self.nums[v & MASK28]) }
        if k == CFG_INT { return cfg_int_val(v, self.nums) as f64 }
        0.0
    }

    /// Resolves dotted/indexed path as a `bool`.
    pub fn get_path_bool(self, path: str) -> bool {
        let nid = resolve_path(self, path)
        if nid == 0 { return false }
        let v = self.nodes[nid].val
        cfg_kind(v) == CFG_BOOL && (v & 1) != 0
    }

    /// Returns number of children of the mapping or sequence at `path` (or `0`).
    pub fn path_len(self, path: str) -> i64 {
        let nid = resolve_path(self, path)
        if nid == 0 { return 0 }
        container_len(self.nodes, nid)
    }

    /// Returns value kind tag at `path` (`0=null, 1=bool, 2=int, 3=float, 4/5=str, 7=seq, 8=map`, or `-1`).
    pub fn path_kind(self, path: str) -> i64 {
        let nid = resolve_path(self, path)
        if nid == 0 { return -1 }
        cfg_kind(self.nodes[nid].val)
    }

    /// Returns integer element `idx` of a root YAML sequence (or `0`).
    pub fn at_i64(self, idx: i64) -> i64 {
        if self.valid == 0 || self.nodes.len() <= 1 { return 0 }
        let nid = array_at(self.nodes, 1, idx)
        if nid == 0 { return 0 }
        let v = self.nodes[nid].val
        let k = cfg_kind(v)
        if k == CFG_INT { return cfg_int_val(v, self.nums) }
        if k == CFG_BOOL { return v & 1 }
        if k == CFG_FLOAT { return math.f64_from_bits(self.nums[v & MASK28]) as i64 }
        0
    }

    /// Returns string element `idx` of a root YAML sequence (or `""`).
    pub fn at_str(self, idx: i64) -> str {
        if self.valid == 0 || self.nodes.len() <= 1 { return str.slice("", 0, 0) }
        let nid = array_at(self.nodes, 1, idx)
        if nid == 0 { return str.slice("", 0, 0) }
        node_to_str(self, nid)
    }

    /// Returns top-level keys of the root mapping as a `StrVec`.
    pub fn keys(self) -> StrVec {
        var out = StrVec.new()
        if self.valid == 0 || self.nodes.len() <= 1 || cfg_kind(self.nodes[1].val) != CFG_TABLE { return out }
        var cur = cfg_first(self.nodes[1].val)
        while cur != 0 {
            let m = self.nodes[cur].meta
            let raw_kl = cfg_key_len_raw(m)
            if hint.likely(raw_kl < CFG_KEY_IN_ARENA) {
                let off = cfg_key_off(m)
                out.push(str.slice(self.src, off, off + raw_kl))
            } else {
                let e = self.nums[cfg_key_off(m)]
                let off = cfg_seg_off(e)
                let len = cfg_seg_len(e)
                if cfg_seg_arena(e) != 0 {
                    out.push(self.arena.slice_str(off, len))
                } else {
                    out.push(str.slice(self.src, off, off + len))
                }
            }
            cur = cfg_next(m)
        }
        out
    }

    /// Transcodes the parsed YAML document into compact RFC 8259 JSON.
    pub fn to_json(self) -> str {
        if self.valid == 0 || self.nodes.len() <= 1 { return str.slice("null", 0, 4) }
        var out = Bytes.with_capacity(self.src_len + 64)
        node_to_json_rec(self, 1, mut out, 0)
        out.to_str()
    }
}

// ---------------------------------------------------------------------------
// Streaming `YamlBuilder` (RAII-freed automatically at scope exit)
// ---------------------------------------------------------------------------
@inline
fn yb_push_indent(mut out: Bytes, n: i64) {
    var i: i64 = 0
    while i < n { out.push(32); i += 1 }
}

@inline
fn yb_needs_quote(s: str, len: i64) -> bool {
    if len == 0 { return true }
    if s[0] < 0 { return true }
    let c0 = s[0]
    if c0 == 32 || c0 == 9 || s[len - 1] == 32 || s[len - 1] == 9 { return true }
    if c0 == 45 || c0 == 63 || c0 == 58 || c0 == 44 || c0 == 91 || c0 == 93 || c0 == 123 || c0 == 125 ||
       c0 == 35 || c0 == 38 || c0 == 42 || c0 == 33 || c0 == 124 || c0 == 62 || c0 == 39 || c0 == 34 ||
       c0 == 37 || c0 == 64 || c0 == 96 || c0 == 126
    {
        return true
    }
    if len == 4 && (eq_src_str_off(s, 0, "true", 0, 4) || eq_src_str_off(s, 0, "True", 0, 4) ||
                    eq_src_str_off(s, 0, "TRUE", 0, 4) || eq_src_str_off(s, 0, "null", 0, 4) ||
                    eq_src_str_off(s, 0, "Null", 0, 4) || eq_src_str_off(s, 0, "NULL", 0, 4))
    {
        return true
    }
    if len == 5 && (eq_src_str_off(s, 0, "false", 0, 5) || eq_src_str_off(s, 0, "False", 0, 5) ||
                    eq_src_str_off(s, 0, "FALSE", 0, 5))
    {
        return true
    }
    if c0 >= 48 && c0 <= 57 {
        var all_num = true
        var i: i64 = 0
        while i < len {
            let c = s[i]
            if !((c >= 48 && c <= 57) || c == 46 || c == 45 || c == 43 || c == 101 || c == 69) {
                all_num = false
                break
            }
            i += 1
        }
        if all_num { return true }
    }
    var i: i64 = 0
    while i < len {
        let c = s[i]
        if c < 32 || c == 127 || c == 58 || c == 35 { return true }
        i += 1
    }
    false
}

@inline
fn yb_write_scalar(mut out: Bytes, v: str) {
    let len = str.len(v)
    if hint.unlikely(yb_needs_quote(v, len)) {
        emit_json_str_src(mut out, v, 0, len)
    } else {
        bytes_push_str_slice(mut out, v, 0, len)
    }
}

/// Streaming YAML 1.2 block serializer with automatic indentation and safe quoting (RAII-freed at scope exit).
pub struct YamlBuilder {
    buf: Bytes,
    indent: i64,
}

impl YamlBuilder {
    /// Creates a new empty `YamlBuilder`.
    pub fn new() -> YamlBuilder {
        YamlBuilder.with_capacity(128)
    }

    /// Creates a `YamlBuilder` pre-allocated with `cap` bytes.
    pub fn with_capacity(cap: i64) -> YamlBuilder {
        let c = if cap > 16 { cap } else { 128 }
        YamlBuilder { buf: Bytes.with_capacity(c), indent: 0 }
    }

    pub fn __drop(mut self) {
        __rt.bytes_free(self.buf)
    }

    /// Begins a nested block mapping under key `k` and increases indentation by 2 spaces.
    pub fn begin_map(mut self, k: str) {
        var b = self.buf
        yb_push_indent(mut b, self.indent)
        yb_write_scalar(mut b, k)
        b.push(58); b.push(10)
        self.indent = self.indent + 2
    }

    /// Ends the current nested block mapping and decreases indentation by 2 spaces.
    pub fn end_map(mut self) {
        if self.indent >= 2 { self.indent = self.indent - 2 }
    }

    /// Begins a nested block sequence under key `k` and increases indentation by 2 spaces.
    pub fn begin_seq(mut self, k: str) {
        var b = self.buf
        yb_push_indent(mut b, self.indent)
        yb_write_scalar(mut b, k)
        b.push(58); b.push(10)
        self.indent = self.indent + 2
    }

    /// Ends the current nested block sequence and decreases indentation by 2 spaces.
    pub fn end_seq(mut self) {
        if self.indent >= 2 { self.indent = self.indent - 2 }
    }

    /// Emits `k: v` with automatic YAML quoting when required.
    pub fn kv_str(mut self, k: str, v: str) {
        var b = self.buf
        yb_push_indent(mut b, self.indent)
        yb_write_scalar(mut b, k)
        b.push(58); b.push(32)
        yb_write_scalar(mut b, v)
        b.push(10)
    }

    /// Emits `k: v` for integer `v`.
    pub fn kv_i64(mut self, k: str, v: i64) {
        var b = self.buf
        yb_push_indent(mut b, self.indent)
        yb_write_scalar(mut b, k)
        b.push(58); b.push(32)
        bytes_push_i64(mut b, v)
        b.push(10)
    }

    /// Emits `k: v` for floating-point `v`.
    pub fn kv_f64(mut self, k: str, v: f64) {
        var b = self.buf
        yb_push_indent(mut b, self.indent)
        yb_write_scalar(mut b, k)
        b.push(58); b.push(32)
        bytes_push_f64(mut b, v)
        b.push(10)
    }

    /// Emits `k: true|false`.
    pub fn kv_bool(mut self, k: str, v: bool) {
        var b = self.buf
        yb_push_indent(mut b, self.indent)
        yb_write_scalar(mut b, k)
        b.push(58); b.push(32)
        if v {
            b.push(116); b.push(114); b.push(117); b.push(101); b.push(10)
        } else {
            b.push(102); b.push(97); b.push(108); b.push(115); b.push(101); b.push(10)
        }
    }

    /// Emits `k: null`.
    pub fn kv_null(mut self, k: str) {
        var b = self.buf
        yb_push_indent(mut b, self.indent)
        yb_write_scalar(mut b, k)
        b.push(58); b.push(32); b.push(110); b.push(117); b.push(108); b.push(108); b.push(10)
    }

    /// Emits a `- v` sequence string item.
    pub fn item_str(mut self, v: str) {
        var b = self.buf
        yb_push_indent(mut b, self.indent)
        b.push(45); b.push(32)
        yb_write_scalar(mut b, v)
        b.push(10)
    }

    /// Emits a `- v` sequence integer item.
    pub fn item_i64(mut self, v: i64) {
        var b = self.buf
        yb_push_indent(mut b, self.indent)
        b.push(45); b.push(32)
        bytes_push_i64(mut b, v)
        b.push(10)
    }

    /// Emits a `- true|false` sequence boolean item.
    pub fn item_bool(mut self, v: bool) {
        var b = self.buf
        yb_push_indent(mut b, self.indent)
        b.push(45); b.push(32)
        if v {
            b.push(116); b.push(114); b.push(117); b.push(101); b.push(10)
        } else {
            b.push(102); b.push(97); b.push(108); b.push(115); b.push(101); b.push(10)
        }
    }

    /// Emits a `# text` comment line at the current indentation level.
    pub fn comment(mut self, text: str) {
        var b = self.buf
        yb_push_indent(mut b, self.indent)
        b.push(35); b.push(32)
        bytes_push_str_slice(mut b, text, 0, str.len(text))
        b.push(10)
    }

    /// Returns the serialized YAML string.
    pub fn finish(self) -> str {
        self.buf.to_str()
    }
}

/// Parses YAML 1.2 string `s` into a zero-copy `YamlDoc` (RAII-freed on scope exit).
pub fn parse(s: str) -> YamlDoc {
    YamlDoc.parse(s)
}

/// Validates YAML 1.2 syntax.
pub fn validate(s: str) -> bool {
    let doc = YamlDoc.parse(s)
    doc.is_valid()
}

/// Parses YAML `s` and converts it directly into compact RFC 8259 JSON.
pub fn to_json(s: str) -> str {
    let doc = YamlDoc.parse(s)
    doc.to_json()
}

/// Creates a new streaming `YamlBuilder` (RAII-freed on scope exit).
pub fn builder() -> YamlBuilder {
    YamlBuilder.new()
}
