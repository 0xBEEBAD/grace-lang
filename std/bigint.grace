//! Grace Arbitrary-Precision Signed Integers (`std.bigint`).
//!
//! Arbitrary-precision arithmetic implemented in Grace.
//! - Base `2^30` (`1_073_741_824`) little-endian limb representation: every limb product
//!   `(2^30 - 1)^2 < 2^60` fits comfortably inside signed `i64` with zero overflow.
//! - Schoolbook multiplication for `< 32` limbs and zero-copy slice **Karatsuba**
//!   recursion for `>= 32` limbs.
//! - Normalized base-`2^30` **Knuth Algorithm D** long division (`O(N * M)`) with
//!   O(N) fast path for single-limb divisors.
//! - Fast chunked base-`10^9` decimal parsing and formatting, O(N) hex/binary/bytes codecs.
//! - Binary exponentiation (`pow`), modular exponentiation (`mod_pow`), Euclidean `gcd`/`lcm`,
//!   and two's-complement bitwise operations (`shl`, `shr`, `bit_and`, `bit_or`, `bit_xor`).

use std.str
use std.bits

const LIMB_BASE: i64 = 1073741824      // 2^30
const LIMB_MASK: i64 = 1073741823      // 2^30 - 1
const DEC_CHUNK_BASE: i64 = 1000000000 // 10^9
const KARATSUBA_THRESHOLD: i64 = 32
const I64_MAX_VAL: i64 = 9223372036854775807
const I64_MIN_VAL: i64 = -9223372036854775807 - 1

/// Arbitrary-precision signed integer stored in canonical base-`2^30` sign-magnitude form.
///
/// Invariants:
/// - `limbs` are stored least-significant limb first, each in `0 .. 2^30 - 1`.
/// - No trailing zero limbs (`limbs.len() == 0` or `limbs[limbs.len() - 1] > 0`).
/// - Zero is always represented as `neg == false` and `limbs.len() == 0`.
pub struct BigInt {
    pub neg: bool,
    pub limbs: Vec[i64],
}

/// Quotient and remainder pair returned by `BigInt.div_rem`.
pub struct DivRem {
    pub quot: BigInt,
    pub rem: BigInt,
}

// ===========================================================================
// Internal Low-Level Limb Kernels (Base 2^30)
// ===========================================================================

fn vec_trim(mut v: Vec[i64]) {
    var n = v.len()
    while n > 0 && v[n - 1] == 0 {
        let _ = v.pop()
        n -= 1
    }
}

fn vec_copy_into(src: Vec[i64], mut dst: Vec[i64]) {
    dst.clear()
    let n = src.len()
    var i: i64 = 0
    while i < n {
        dst.push(src[i])
        i += 1
    }
}

fn cmp_mag(a: Vec[i64], b: Vec[i64]) -> i64 {
    let na = a.len()
    let nb = b.len()
    if na < nb { return -1 }
    if na > nb { return 1 }
    var i = na - 1
    while i >= 0 {
        let ai = a[i]
        let bi = b[i]
        if ai < bi { return -1 }
        if ai > bi { return 1 }
        i -= 1
    }
    0
}

// Precondition: |a| >= |b|
fn sub_mag_into(a: Vec[i64], b: Vec[i64], mut out: Vec[i64]) {
    out.clear()
    let na = a.len()
    let nb = b.len()
    var borrow: i64 = 0
    var i: i64 = 0
    while i < na {
        let bv = if i < nb { b[i] } else { 0 }
        var diff = a[i] - bv - borrow
        if diff < 0 {
            diff += LIMB_BASE
            borrow = 1
        } else {
            borrow = 0
        }
        out.push(diff)
        i += 1
    }
    vec_trim(mut out)
}

// In-place `dst += src * B^shift` (grows `dst` if needed)
fn vec_add_shifted(mut dst: Vec[i64], src: Vec[i64], shift: i64) {
    let sn = src.len()
    if sn == 0 { return }
    let need = shift + sn
    while dst.len() < need {
        dst.push(0)
    }
    var carry: i64 = 0
    var i: i64 = 0
    while i < sn {
        let idx = shift + i
        let s = dst[idx] + src[i] + carry
        dst[idx] = s & LIMB_MASK
        carry = s >> 30
        i += 1
    }
    var k = shift + sn
    while carry > 0 {
        if k >= dst.len() {
            dst.push(carry & LIMB_MASK)
            carry = carry >> 30
        } else {
            let s = dst[k] + carry
            dst[k] = s & LIMB_MASK
            carry = s >> 30
        }
        k += 1
    }
}

// Adds two limb slices `a[a_off..a_off+a_len]` + `b[b_off..b_off+b_len]` into `out`
fn vec_add_slices(
    a: Vec[i64], a_off: i64, a_len: i64,
    b: Vec[i64], b_off: i64, b_len: i64,
    mut out: Vec[i64]
) {
    out.clear()
    let n = if a_len > b_len { a_len } else { b_len }
    var carry: i64 = 0
    var i: i64 = 0
    while i < n {
        let av = if i < a_len { a[a_off + i] } else { 0 }
        let bv = if i < b_len { b[b_off + i] } else { 0 }
        let s = av + bv + carry
        out.push(s & LIMB_MASK)
        carry = s >> 30
        i += 1
    }
    if carry > 0 {
        out.push(carry)
    }
    vec_trim(mut out)
}

// In-place `dst -= src` (precondition: dst >= src)
fn vec_sub_inplace(mut dst: Vec[i64], src: Vec[i64]) {
    let dn = dst.len()
    let sn = src.len()
    var borrow: i64 = 0
    var i: i64 = 0
    while i < sn || borrow > 0 {
        let sv = if i < sn { src[i] } else { 0 }
        var diff = dst[i] - sv - borrow
        if diff < 0 {
            diff += LIMB_BASE
            borrow = 1
        } else {
            borrow = 0
        }
        dst[i] = diff
        i += 1
        if i >= dn { break }
    }
    vec_trim(mut dst)
}

// In-place `v = v * mul + add` where `0 <= mul <= 10^9 < 2^30` and `0 <= add < 2^30`
fn vec_mul_add_small(mut v: Vec[i64], mul: i64, add: i64) {
    let n = v.len()
    var carry = add
    var i: i64 = 0
    while i < n {
        let prod = v[i] * mul + carry
        v[i] = prod & LIMB_MASK
        carry = prod >> 30
        i += 1
    }
    while carry > 0 {
        v.push(carry & LIMB_MASK)
        carry = carry >> 30
    }
}

// In-place `v += 1`
fn vec_inc_one(mut v: Vec[i64]) {
    let n = v.len()
    var carry: i64 = 1
    var i: i64 = 0
    while i < n && carry > 0 {
        let s = v[i] + carry
        v[i] = s & LIMB_MASK
        carry = s >> 30
        i += 1
    }
    if carry > 0 {
        v.push(carry)
    }
}

// In-place `v -= 1` (precondition: v > 0)
fn vec_dec_one(mut v: Vec[i64]) {
    let n = v.len()
    var i: i64 = 0
    while i < n {
        if v[i] > 0 {
            v[i] = v[i] - 1
            break
        }
        v[i] = LIMB_MASK
        i += 1
    }
    vec_trim(mut v)
}

// Hybrid Schoolbook (< 32 limbs) + Karatsuba (>= 32 limbs) unsigned multiplication
fn mul_mag_slice(
    a: Vec[i64], a_off: i64, a_len_in: i64,
    b: Vec[i64], b_off: i64, b_len_in: i64,
    mut out: Vec[i64]
) {
    var a_len = a_len_in
    while a_len > 0 && a[a_off + a_len - 1] == 0 { a_len -= 1 }
    var b_len = b_len_in
    while b_len > 0 && b[b_off + b_len - 1] == 0 { b_len -= 1 }
    out.clear()
    if a_len == 0 || b_len == 0 { return }

    let total = a_len + b_len
    var zi: i64 = 0
    while zi < total {
        out.push(0)
        zi += 1
    }

    // Schoolbook fast path for small operands
    if a_len < KARATSUBA_THRESHOLD || b_len < KARATSUBA_THRESHOLD {
        var i: i64 = 0
        while i < a_len {
            let ai = a[a_off + i]
            if ai != 0 {
                var carry: i64 = 0
                var j: i64 = 0
                while j < b_len {
                    let prod = out[i + j] + ai * b[b_off + j] + carry
                    out[i + j] = prod & LIMB_MASK
                    carry = prod >> 30
                    j += 1
                }
                var k = i + b_len
                while carry > 0 {
                    let s = out[k] + carry
                    out[k] = s & LIMB_MASK
                    carry = s >> 30
                    k += 1
                }
            }
            i += 1
        }
        vec_trim(mut out)
        return
    }

    // Karatsuba recursion: split at `m = ceil(max(a_len, b_len) / 2)`
    let max_len = if a_len > b_len { a_len } else { b_len }
    let m = (max_len + 1) / 2
    let a_lo_len = if a_len < m { a_len } else { m }
    let a_hi_len = a_len - a_lo_len
    let b_lo_len = if b_len < m { b_len } else { m }
    let b_hi_len = b_len - b_lo_len

    // Unbalanced shortcut when one operand fits in the low half
    if b_hi_len == 0 {
        var p0 = Vec.with_capacity(a_lo_len + b_len)
        mul_mag_slice(a, a_off, a_lo_len, b, b_off, b_len, mut p0)
        var p1 = Vec.with_capacity(a_hi_len + b_len)
        mul_mag_slice(a, a_off + m, a_hi_len, b, b_off, b_len, mut p1)
        vec_add_shifted(mut out, p0, 0)
        vec_add_shifted(mut out, p1, m)
        vec_trim(mut out)
        return
    }
    if a_hi_len == 0 {
        var p0 = Vec.with_capacity(a_len + b_lo_len)
        mul_mag_slice(a, a_off, a_len, b, b_off, b_lo_len, mut p0)
        var p1 = Vec.with_capacity(a_len + b_hi_len)
        mul_mag_slice(a, a_off, a_len, b, b_off + m, b_hi_len, mut p1)
        vec_add_shifted(mut out, p0, 0)
        vec_add_shifted(mut out, p1, m)
        vec_trim(mut out)
        return
    }

    // Standard 3-product Karatsuba:
    // z0 = a_lo * b_lo
    // z2 = a_hi * b_hi
    // z1 = (a_lo + a_hi) * (b_lo + b_hi) - z0 - z2
    // result = z0 + z1 * B^m + z2 * B^(2m)
    var z0 = Vec.with_capacity(a_lo_len + b_lo_len)
    mul_mag_slice(a, a_off, a_lo_len, b, b_off, b_lo_len, mut z0)

    var z2 = Vec.with_capacity(a_hi_len + b_hi_len)
    mul_mag_slice(a, a_off + m, a_hi_len, b, b_off + m, b_hi_len, mut z2)

    var a_sum = Vec.with_capacity(m + 1)
    vec_add_slices(a, a_off, a_lo_len, a, a_off + m, a_hi_len, mut a_sum)

    var b_sum = Vec.with_capacity(m + 1)
    vec_add_slices(b, b_off, b_lo_len, b, b_off + m, b_hi_len, mut b_sum)

    var z1 = Vec.with_capacity(a_sum.len() + b_sum.len())
    mul_mag_slice(a_sum, 0, a_sum.len(), b_sum, 0, b_sum.len(), mut z1)
    vec_sub_inplace(mut z1, z0)
    vec_sub_inplace(mut z1, z2)

    vec_add_shifted(mut out, z0, 0)
    vec_add_shifted(mut out, z1, m)
    vec_add_shifted(mut out, z2, m + m)
    vec_trim(mut out)
}

// Knuth Algorithm D (TAOCP Vol. 2 §4.3.1) normalized unsigned long division in base 2^30.
// Precondition: v.len() > 0 and v[v.len() - 1] > 0.
fn div_rem_mag_into(u: Vec[i64], v: Vec[i64], mut q_out: Vec[i64], mut r_out: Vec[i64]) {
    q_out.clear()
    r_out.clear()
    let u_len = u.len()
    let n = v.len()
    assert(n > 0, "BigInt: division by zero")

    let c = cmp_mag(u, v)
    if c < 0 {
        vec_copy_into(u, mut r_out)
        return
    }
    if c == 0 {
        q_out.push(1)
        return
    }

    // Fast path: single-limb divisor O(u_len)
    if n == 1 {
        let d = v[0]
        var zi: i64 = 0
        while zi < u_len {
            q_out.push(0)
            zi += 1
        }
        var rem: i64 = 0
        var i = u_len - 1
        while i >= 0 {
            let cur = (rem << 30) | u[i]
            let qi = cur / d
            rem = cur - qi * d
            q_out[i] = qi
            i -= 1
        }
        vec_trim(mut q_out)
        if rem > 0 {
            r_out.push(rem)
        }
        return
    }

    // D1: Normalize so vn[n - 1] >= 2^29
    let m = u_len - n
    let top_bits = 64 - bits.clz(v[n - 1])
    let s = 30 - top_bits
    let rs = 30 - s

    var vn = Vec.zeroed(n)
    var un = Vec.zeroed(u_len + 1)
    if s == 0 {
        var i: i64 = 0
        while i < n {
            vn[i] = v[i]
            i += 1
        }
        i = 0
        while i < u_len {
            un[i] = u[i]
            i += 1
        }
        un[u_len] = 0
    } else {
        var i = n - 1
        while i > 0 {
            vn[i] = ((v[i] << s) & LIMB_MASK) | (v[i - 1] >> rs)
            i -= 1
        }
        vn[0] = (v[0] << s) & LIMB_MASK

        un[u_len] = u[u_len - 1] >> rs
        i = u_len - 1
        while i > 0 {
            un[i] = ((u[i] << s) & LIMB_MASK) | (u[i - 1] >> rs)
            i -= 1
        }
        un[0] = (u[0] << s) & LIMB_MASK
    }

    var qi_init: i64 = 0
    while qi_init <= m {
        q_out.push(0)
        qi_init += 1
    }

    let v_hi = vn[n - 1]
    let v_lo = vn[n - 2]

    // D2: Main quotient-digit loop from j = m down to 0
    var j = m
    while j >= 0 {
        // D3: Compute trial quotient qhat and remainder rhat
        let u_hi = un[j + n]
        let u_mid = un[j + n - 1]
        let u_lo = un[j + n - 2]
        var qhat: i64 = 0
        var rhat: i64 = 0
        if u_hi == v_hi {
            qhat = LIMB_BASE - 1
            rhat = u_mid + v_hi
        } else {
            let num = (u_hi << 30) | u_mid
            qhat = num / v_hi
            rhat = num - qhat * v_hi
        }
        while rhat < LIMB_BASE && qhat * v_lo > ((rhat << 30) | u_lo) {
            qhat -= 1
            rhat += v_hi
        }

        // D4: Multiply and subtract `un[j..j+n] -= qhat * vn[0..n-1]`
        var borrow: i64 = 0
        var i: i64 = 0
        while i < n {
            let prod = qhat * vn[i] + borrow
            let prod_lo = prod & LIMB_MASK
            borrow = prod >> 30
            var diff = un[j + i] - prod_lo
            if diff < 0 {
                diff += LIMB_BASE
                borrow += 1
            }
            un[j + i] = diff
            i += 1
        }
        let top_diff = un[j + n] - borrow

        // D5 & D6: Test remainder; rare add-back if qhat was 1 too large
        if top_diff < 0 {
            qhat -= 1
            var carry: i64 = 0
            i = 0
            while i < n {
                let ssum = un[j + i] + vn[i] + carry
                un[j + i] = ssum & LIMB_MASK
                carry = ssum >> 30
                i += 1
            }
            un[j + n] = top_diff + carry
        } else {
            un[j + n] = top_diff
        }

        q_out[j] = qhat
        j -= 1
    }

    // D8: Unnormalize remainder `un[0..n-1] >> s`
    if s == 0 {
        var i: i64 = 0
        while i < n {
            r_out.push(un[i])
            i += 1
        }
    } else {
        var i: i64 = 0
        while i < n - 1 {
            r_out.push((un[i] >> s) | ((un[i + 1] << rs) & LIMB_MASK))
            i += 1
        }
        r_out.push(un[n - 1] >> s)
    }

    vec_trim(mut q_out)
    vec_trim(mut r_out)
}

// Bitwise op helper for two's-complement arithmetic (`op`: 0 = AND, 1 = OR, 2 = XOR)
fn bitwise_op_impl(a: BigInt, b: BigInt, op: i64) -> BigInt {
    let na = a.limbs.len()
    let nb = b.limbs.len()
    let n = if na > nb { na } else { nb }

    // Fast path: both non-negative
    if !a.neg && !b.neg {
        var res = BigInt { neg: false, limbs: Vec.with_capacity(n) }
        var out = res.limbs
        var i: i64 = 0
        while i < n {
            let av = if i < na { a.limbs[i] } else { 0 }
            let bv = if i < nb { b.limbs[i] } else { 0 }
            var rv: i64 = 0
            if op == 0 { rv = av & bv }
            else if op == 1 { rv = av | bv }
            else { rv = av ^ bv }
            out.push(rv)
            i += 1
        }
        vec_trim(mut out)
        return res
    }

    // General two's-complement path for signed operands:
    // For negative `-M`, two's complement is `~ (M - 1)` with sign-extension `LIMB_MASK`.
    var a_m1 = Vec.with_capacity(na)
    if a.neg {
        vec_copy_into(a.limbs, mut a_m1)
        vec_dec_one(mut a_m1)
    }
    var b_m1 = Vec.with_capacity(nb)
    if b.neg {
        vec_copy_into(b.limbs, mut b_m1)
        vec_dec_one(mut b_m1)
    }

    let sa = if a.neg { 1 } else { 0 }
    let sb = if b.neg { 1 } else { 0 }
    var res_neg = false
    if op == 0 { res_neg = (sa & sb) != 0 }
    else if op == 1 { res_neg = (sa | sb) != 0 }
    else { res_neg = (sa ^ sb) != 0 }

    var res = BigInt { neg: res_neg, limbs: Vec.with_capacity(n + 1) }
    var out = res.limbs
    var i: i64 = 0
    while i < n {
        var av: i64 = 0
        if a.neg {
            let raw = if i < a_m1.len() { a_m1[i] } else { 0 }
            av = LIMB_MASK ^ raw
        } else {
            av = if i < na { a.limbs[i] } else { 0 }
        }

        var bv: i64 = 0
        if b.neg {
            let raw = if i < b_m1.len() { b_m1[i] } else { 0 }
            bv = LIMB_MASK ^ raw
        } else {
            bv = if i < nb { b.limbs[i] } else { 0 }
        }

        var rv: i64 = 0
        if op == 0 { rv = av & bv }
        else if op == 1 { rv = av | bv }
        else { rv = av ^ bv }

        if res_neg {
            out.push(LIMB_MASK ^ rv)
        } else {
            out.push(rv)
        }
        i += 1
    }

    if res_neg {
        vec_inc_one(mut out)
    }
    vec_trim(mut out)
    if out.len() == 0 {
        res.neg = false
    }
    res
}

// Subtraction uses the same magnitude operations with the sign of b reversed.
fn add_signed(a: BigInt, b: BigInt, b_neg: bool) -> BigInt {
    let na = a.limbs.len()
    let nb = b.limbs.len()
    if nb == 0 { return a.clone() }
    let cmp = if a.neg == b_neg { 0 } else { cmp_mag(a.limbs, b.limbs) }
    if a.neg != b_neg && cmp == 0 { return BigInt.zero() }
    let cap = if na > nb { na } else { nb }
    var res = BigInt { neg: a.neg, limbs: Vec.with_capacity(cap + 1) }
    var out = res.limbs
    if a.neg == b_neg {
        vec_add_slices(a.limbs, 0, na, b.limbs, 0, nb, mut out)
    } else if cmp > 0 {
        sub_mag_into(a.limbs, b.limbs, mut out)
    } else {
        sub_mag_into(b.limbs, a.limbs, mut out)
        res.neg = b_neg
    }
    res
}

fn hex_digit_val(ch: i64) -> i64 {
    if ch >= 48 && ch <= 57 { return ch - 48 }
    if ch >= 65 && ch <= 70 { return ch - 55 }
    if ch >= 97 && ch <= 102 { return ch - 87 }
    -1
}

fn push_dec_chunk_padded(mut sb: StringBuilder, v: i64) {
    var place = DEC_CHUNK_BASE / 10
    while place > 1 && v < place {
        sb.push_byte(48)
        place /= 10
    }
    sb.push_i64(v)
}

fn append_dec_small(limbs: Vec[i64], pad_chunks: i64, mut sb: StringBuilder) {
    let n = limbs.len()
    if n == 0 {
        var zi: i64 = 0
        while zi < pad_chunks {
            sb.push_str("000000000")
            zi += 1
        }
        return
    }
    var tmp = Vec.with_capacity(n)
    vec_copy_into(limbs, mut tmp)
    var chunks = Vec.with_capacity(n + 2)
    while tmp.len() > 0 {
        var rem: i64 = 0
        var i = tmp.len() - 1
        while i >= 0 {
            let cur = (rem << 30) | tmp[i]
            let q = cur / DEC_CHUNK_BASE
            rem = cur - q * DEC_CHUNK_BASE
            tmp[i] = q
            i -= 1
        }
        vec_trim(mut tmp)
        chunks.push(rem)
    }
    let nc = chunks.len()
    if pad_chunks > 0 {
        var zi: i64 = nc
        while zi < pad_chunks {
            sb.push_str("000000000")
            zi += 1
        }
        var ci = nc - 1
        while ci >= 0 {
            push_dec_chunk_padded(mut sb, chunks[ci])
            ci -= 1
        }
    } else {
        sb.push_i64(chunks[nc - 1])
        var ci = nc - 2
        while ci >= 0 {
            push_dec_chunk_padded(mut sb, chunks[ci])
            ci -= 1
        }
    }
}

fn append_dec_dc(
    limbs: Vec[i64],
    level: i64,
    pow_data: Vec[i64],
    pow_off: Vec[i64],
    pow_len: Vec[i64],
    pad_chunks: i64,
    mut sb: StringBuilder
) {
    if limbs.len() <= 32 || level < 0 {
        append_dec_small(limbs, pad_chunks, mut sb)
        return
    }
    let poff = pow_off[level]
    let plen = pow_len[level]
    let half_chunks = 1 << level
    if limbs.len() < plen {
        append_dec_dc(limbs, level - 1, pow_data, pow_off, pow_len, pad_chunks, mut sb)
        return
    }
    var div_limbs = Vec.with_capacity(plen)
    var pi: i64 = 0
    while pi < plen {
        div_limbs.push(pow_data[poff + pi])
        pi += 1
    }
    if cmp_mag(limbs, div_limbs) < 0 {
        append_dec_dc(limbs, level - 1, pow_data, pow_off, pow_len, pad_chunks, mut sb)
        return
    }
    var q = Vec.with_capacity(limbs.len() - plen + 1)
    var r = Vec.with_capacity(plen)
    div_rem_mag_into(limbs, div_limbs, mut q, mut r)
    let hi_pad = if pad_chunks > half_chunks { pad_chunks - half_chunks } else { 0 }
    append_dec_dc(q, level - 1, pow_data, pow_off, pow_len, hi_pad, mut sb)
    append_dec_dc(r, level - 1, pow_data, pow_off, pow_len, half_chunks, mut sb)
}

// ===========================================================================
// `BigInt` Public API
// ===========================================================================

impl BigInt {
    /// Returns `0`.
    pub fn zero() -> BigInt {
        BigInt { neg: false, limbs: Vec.new() }
    }

    /// Returns `1`.
    pub fn one() -> BigInt {
        var res = BigInt { neg: false, limbs: Vec.with_capacity(1) }
        var out = res.limbs
        out.push(1)
        res
    }

    /// Constructs a `BigInt` from a signed 64-bit integer (handles full `i64` range including `i64::MIN`).
    pub fn from_i64(v: i64) -> BigInt {
        if v == 0 {
            return BigInt.zero()
        }
        if v == I64_MIN_VAL {
            // 2^63 = 8 * (2^30)^2
            var res = BigInt { neg: true, limbs: Vec.with_capacity(3) }
            var out = res.limbs
            out.push(0)
            out.push(0)
            out.push(8)
            return res
        }
        let neg = v < 0
        var mag = if neg { 0 - v } else { v }
        var res = BigInt { neg: neg, limbs: Vec.with_capacity(3) }
        var out = res.limbs
        while mag > 0 {
            out.push(mag & LIMB_MASK)
            mag = mag >> 30
        }
        res
    }

    /// Parses a `BigInt` from decimal, `0x`/`0X` hex, `0b`/`0B` binary, or `0o`/`0O` octal string.
    /// Accepts surrounding whitespace, an optional sign, and single `_` separators between digits.
    /// Empty or malformed input returns zero.
    pub fn from_str(s: str) -> BigInt {
        let slen = str.len(s)
        var start: i64 = 0
        var end = slen
        while start < end {
            let c = str.byte_at(s, start)
            if c == 32 || c == 9 || c == 10 || c == 13 { start += 1 }
            else { break }
        }
        while end > start {
            let c = str.byte_at(s, end - 1)
            if c == 32 || c == 9 || c == 10 || c == 13 { end -= 1 }
            else { break }
        }
        if start >= end { return BigInt.zero() }

        var neg = false
        let first = str.byte_at(s, start)
        if first == 45 {
            neg = true
            start += 1
        } else if first == 43 {
            start += 1
        }
        if start >= end { return BigInt.zero() }

        // Detect radix prefix: 0x/0X, 0b/0B, 0o/0O
        var radix: i64 = 10
        if start + 1 < end && str.byte_at(s, start) == 48 {
            let p = str.byte_at(s, start + 1)
            if p == 120 || p == 88 {
                radix = 16
                start += 2
            } else if p == 98 || p == 66 {
                radix = 2
                start += 2
            } else if p == 111 || p == 79 {
                radix = 8
                start += 2
            }
        }
        if start >= end { return BigInt.zero() }

        // Fast linear-time power-of-two radix parsing (hex, binary, octal)
        if radix == 16 || radix == 2 || radix == 8 {
            let bpd = if radix == 16 { 4 } else if radix == 8 { 3 } else { 1 }
            let est_limbs = (((end - start) * bpd) / 30) + 2
            var res = BigInt { neg: neg, limbs: Vec.with_capacity(est_limbs) }
            var out = res.limbs
            var acc: i64 = 0
            var acc_bits: i64 = 0
            var i = end - 1
            while i >= start {
                let ch = str.byte_at(s, i)
                if ch == 95 {
                    if i == start || i + 1 == end || str.byte_at(s, i + 1) == 95 {
                        return BigInt.zero()
                    }
                    i -= 1
                    continue
                }
                let d = hex_digit_val(ch)
                if d < 0 || d >= radix {
                    return BigInt.zero()
                }
                acc = acc | (d << acc_bits)
                acc_bits += bpd
                if acc_bits >= 30 {
                    out.push(acc & LIMB_MASK)
                    acc = acc >> 30
                    acc_bits -= 30
                }
                i -= 1
            }
            if acc > 0 {
                out.push(acc)
            }
            vec_trim(mut out)
            if out.len() == 0 { res.neg = false }
            return res
        }

        // Fast base-10^9 chunked decimal parsing
        let est_limbs = ((end - start) / 9) + 2
        var res = BigInt { neg: neg, limbs: Vec.with_capacity(est_limbs) }
        var out = res.limbs
        var chunk: i64 = 0
        var chunk_mul: i64 = 1
        var chunk_digits: i64 = 0
        var i = start
        while i < end {
            let ch = str.byte_at(s, i)
            if ch == 95 {
                if i == start || i + 1 == end || str.byte_at(s, i + 1) == 95 {
                    return BigInt.zero()
                }
                i += 1
                continue
            }
            if ch < 48 || ch > 57 {
                return BigInt.zero()
            }
            chunk = chunk * 10 + (ch - 48)
            chunk_mul = chunk_mul * 10
            chunk_digits += 1
            if chunk_digits == 9 {
                vec_mul_add_small(mut out, chunk_mul, chunk)
                chunk = 0
                chunk_mul = 1
                chunk_digits = 0
            }
            i += 1
        }
        if chunk_digits > 0 {
            vec_mul_add_small(mut out, chunk_mul, chunk)
        }
        vec_trim(mut out)
        if out.len() == 0 { res.neg = false }
        res
    }

    /// Constructs a non-negative `BigInt` from unsigned big-endian bytes in O(N) time.
    pub fn from_be_bytes(b: Bytes) -> BigInt {
        let blen = b.len()
        var first: i64 = 0
        while first < blen && b[first] == 0 {
            first += 1
        }
        if first >= blen {
            return BigInt.zero()
        }
        let nbytes = blen - first
        let est_limbs = ((nbytes * 8) / 30) + 2
        var res = BigInt { neg: false, limbs: Vec.with_capacity(est_limbs) }
        var out = res.limbs
        var acc: i64 = 0
        var acc_bits: i64 = 0
        var i = blen - 1
        while i >= first {
            let byte_v = b[i] & 255
            acc = acc | (byte_v << acc_bits)
            acc_bits += 8
            if acc_bits >= 30 {
                out.push(acc & LIMB_MASK)
                acc = acc >> 30
                acc_bits -= 30
            }
            i -= 1
        }
        if acc > 0 {
            out.push(acc)
        }
        vec_trim(mut out)
        res
    }

    /// Returns a deep copy of this `BigInt`.
    pub fn clone(self) -> BigInt {
        let n = self.limbs.len()
        var res = BigInt { neg: self.neg, limbs: Vec.with_capacity(n) }
        var out = res.limbs
        var i: i64 = 0
        while i < n {
            out.push(self.limbs[i])
            i += 1
        }
        if out.len() == 0 { res.neg = false }
        res
    }

    /// Returns `true` if `self == 0`.
    pub fn is_zero(self) -> bool {
        self.limbs.len() == 0
    }

    /// Returns `true` if `self < 0`.
    pub fn is_neg(self) -> bool {
        self.neg && self.limbs.len() > 0
    }

    /// Returns `true` if `self > 0`.
    pub fn is_pos(self) -> bool {
        !self.neg && self.limbs.len() > 0
    }

    /// Returns `true` if `self` is even (`0` is even).
    pub fn is_even(self) -> bool {
        self.limbs.len() == 0 || (self.limbs[0] & 1) == 0
    }

    /// Returns `true` if `self` is odd.
    pub fn is_odd(self) -> bool {
        self.limbs.len() > 0 && (self.limbs[0] & 1) == 1
    }

    /// Returns `-1` if negative, `0` if zero, or `1` if positive.
    pub fn signum(self) -> i64 {
        if self.limbs.len() == 0 { return 0 }
        if self.neg { -1 } else { 1 }
    }

    /// Returns the number of significant bits in `|self|` (`0` for `0`).
    pub fn bit_len(self) -> i64 {
        let n = self.limbs.len()
        if n == 0 { return 0 }
        let top = self.limbs[n - 1]
        (n - 1) * 30 + (64 - bits.clz(top))
    }

    /// Converts to signed `i64` (exact for all `i64` values; saturates outside `[i64::MIN, i64::MAX]`).
    pub fn to_i64(self) -> i64 {
        let n = self.limbs.len()
        if n == 0 { return 0 }
        let l = self.limbs
        if n > 3 || (n == 3 && l[2] >= 8) {
            return if self.neg { I64_MIN_VAL } else { I64_MAX_VAL }
        }
        var mag = l[0]
        if n >= 2 { mag = mag | (l[1] << 30) }
        if n == 3 { mag = mag | (l[2] << 60) }
        if self.neg { 0 - mag } else { mag }
    }

    /// Formats `self` as a base-10 decimal string using fast chunked base-`10^9` conversion.
    pub fn to_str(self) -> str {
        let n = self.limbs.len()
        if n == 0 { return str.slice("0", 0, 1) }
        var sb = StringBuilder.with_capacity(n * 10 + 2)
        if self.neg {
            sb.push_byte(45)
        }
        if n < 48 {
            append_dec_small(self.limbs, 0, mut sb)
            return sb.finish()
        }
        var pow_data = Vec.with_capacity(n * 2)
        var pow_off = Vec.with_capacity(16)
        var pow_len = Vec.with_capacity(16)
        pow_off.push(0)
        pow_data.push(DEC_CHUNK_BASE)
        pow_len.push(1)
        var sq = Vec.with_capacity(n)
        while pow_len[pow_len.len() - 1] * 2 <= n {
            let last = pow_len.len() - 1
            let loff = pow_off[last]
            let llen = pow_len[last]
            mul_mag_slice(pow_data, loff, llen, pow_data, loff, llen, mut sq)
            pow_off.push(pow_data.len())
            let slen = sq.len()
            var si: i64 = 0
            while si < slen {
                pow_data.push(sq[si])
                si += 1
            }
            pow_len.push(slen)
        }
        append_dec_dc(self.limbs, pow_len.len() - 1, pow_data, pow_off, pow_len, 0, mut sb)
        sb.finish()
    }

    /// Formats `self` as a lowercase hexadecimal string without `"0x"` prefix (leading `"-"` if negative).
    pub fn to_hex(self) -> str {
        let n = self.limbs.len()
        if n == 0 { return "0" }
        let bl = self.bit_len()
        let nibbles = (bl + 3) / 4
        var sb = StringBuilder.with_capacity(nibbles + 2)
        if self.neg {
            sb.push_byte(45)
        }
        let l = self.limbs
        var k = nibbles - 1
        while k >= 0 {
            let bit_pos = k * 4
            let li = bit_pos / 30
            let bo = bit_pos - li * 30
            var nib: i64 = 0
            if bo <= 26 {
                nib = (l[li] >> bo) & 15
            } else {
                let lo = l[li] >> bo
                let hi = if li + 1 < n { l[li + 1] } else { 0 }
                nib = (lo | (hi << (30 - bo))) & 15
            }
            if nib < 10 {
                sb.push_byte(48 + nib)
            } else {
                sb.push_byte(87 + nib)
            }
            k -= 1
        }
        sb.finish()
    }

    /// Serializes the magnitude `|self|` as minimal unsigned big-endian bytes (`[0]` for zero).
    pub fn to_be_bytes(self) -> Bytes {
        let n = self.limbs.len()
        if n == 0 {
            var z = Bytes.with_capacity(1)
            z.push(0)
            return z
        }
        let bl = self.bit_len()
        let nbytes = (bl + 7) / 8
        var out = Bytes.with_capacity(nbytes)
        let l = self.limbs
        var bi = nbytes - 1
        while bi >= 0 {
            let bit_pos = bi * 8
            let li = bit_pos / 30
            let bo = bit_pos - li * 30
            var bv: i64 = 0
            if bo <= 22 {
                bv = (l[li] >> bo) & 255
            } else {
                let lo = l[li] >> bo
                let hi = if li + 1 < n { l[li + 1] } else { 0 }
                bv = (lo | (hi << (30 - bo))) & 255
            }
            out.push(bv)
            bi -= 1
        }
        out
    }

    /// Returns `|self|`.
    pub fn abs(self) -> BigInt {
        var res = self.clone()
        res.neg = false
        res
    }

    /// Returns `-self`.
    pub fn negate(self) -> BigInt {
        var res = self.clone()
        res.neg = !self.neg && !self.is_zero()
        res
    }

    /// Three-way comparison: returns `-1` (`self < other`), `0` (`self == other`), or `1` (`self > other`).
    pub fn cmp(self, other: BigInt) -> i64 {
        let sz = self.limbs.len() == 0
        let oz = other.limbs.len() == 0
        if sz && oz { return 0 }
        if self.neg != other.neg {
            return if self.neg { -1 } else { 1 }
        }
        let mc = cmp_mag(self.limbs, other.limbs)
        if self.neg { 0 - mc } else { mc }
    }

    /// Returns `true` if `self == other`.
    pub fn eq(self, other: BigInt) -> bool { self.cmp(other) == 0 }

    /// Returns `true` if `self != other`.
    pub fn ne(self, other: BigInt) -> bool { self.cmp(other) != 0 }

    /// Returns `true` if `self < other`.
    pub fn lt(self, other: BigInt) -> bool { self.cmp(other) < 0 }

    /// Returns `true` if `self <= other`.
    pub fn le(self, other: BigInt) -> bool { self.cmp(other) <= 0 }

    /// Returns `true` if `self > other`.
    pub fn gt(self, other: BigInt) -> bool { self.cmp(other) > 0 }

    /// Returns `true` if `self >= other`.
    pub fn ge(self, other: BigInt) -> bool { self.cmp(other) >= 0 }

    /// Returns `self + other`. For an immutable binding, use `bigint.add(a, b)`
    /// with compilers that classify all methods named `add` as mutating.
    pub fn add(self, other: BigInt) -> BigInt {
        add_signed(self, other, other.neg)
    }

    /// Returns `self - other`.
    pub fn sub(self, other: BigInt) -> BigInt {
        add_signed(self, other, !other.neg)
    }

    /// Returns `self * other` (uses schoolbook for `< 32` limbs and Karatsuba for `>= 32` limbs).
    pub fn mul(self, other: BigInt) -> BigInt {
        let na = self.limbs.len()
        let nb = other.limbs.len()
        if na == 0 || nb == 0 { return BigInt.zero() }
        var res = BigInt {
            neg: self.neg != other.neg,
            limbs: Vec.with_capacity(na + nb),
        }
        var out = res.limbs
        mul_mag_slice(self.limbs, 0, na, other.limbs, 0, nb, mut out)
        if out.len() == 0 { res.neg = false }
        res
    }

    /// Truncated division returning both quotient and remainder (`self == quot * other + rem`, `|rem| < |other|`).
    /// Traps if `other == 0`.
    pub fn div_rem(self, other: BigInt) -> DivRem {
        assert(!other.is_zero(), "BigInt: division by zero")
        if self.is_zero() {
            return DivRem { quot: BigInt.zero(), rem: BigInt.zero() }
        }
        let na = self.limbs.len()
        let nb = other.limbs.len()
        let q_cap = if na >= nb { na - nb + 1 } else { 1 }
        var q = BigInt { neg: self.neg != other.neg, limbs: Vec.with_capacity(q_cap) }
        var r = BigInt { neg: self.neg, limbs: Vec.with_capacity(nb) }
        var ql = q.limbs
        var rl = r.limbs
        div_rem_mag_into(self.limbs, other.limbs, mut ql, mut rl)
        if ql.len() == 0 { q.neg = false }
        if rl.len() == 0 { r.neg = false }
        DivRem { quot: q, rem: r }
    }

    /// Returns truncated quotient `self / other` (rounded toward zero). Traps if `other == 0`.
    pub fn div(self, other: BigInt) -> BigInt {
        let dr = self.div_rem(other)
        dr.quot
    }

    /// Returns truncated remainder `self % other` (same sign as `self`). Traps if `other == 0`.
    pub fn rem(self, other: BigInt) -> BigInt {
        let dr = self.div_rem(other)
        dr.rem
    }

    /// Returns `self ^ exp` using binary exponentiation (`exp < 0` returns `0`; `0^0 == 1`).
    pub fn pow(self, exp: i64) -> BigInt {
        if exp < 0 { return BigInt.zero() }
        if exp == 0 { return BigInt.one() }
        if exp == 1 { return self.clone() }
        var res = BigInt.one()
        var base = self.clone()
        var e = exp
        while e > 0 {
            if (e & 1) != 0 {
                res = res.mul(base)
            }
            e = e >> 1
            if e > 0 {
                base = base.mul(base)
            }
        }
        res
    }

    /// Computes modular exponentiation `(self ^ exp) mod modulus` in `[0, modulus - 1]`.
    /// Requires `modulus > 0` and `exp >= 0`.
    pub fn mod_pow(self, exp: BigInt, modulus: BigInt) -> BigInt {
        assert(modulus.is_pos(), "BigInt.mod_pow: modulus must be positive")
        assert(!exp.is_neg(), "BigInt.mod_pow: exponent must be non-negative")
        let one = BigInt.one()
        if modulus.eq(one) {
            return BigInt.zero()
        }
        if exp.is_zero() {
            return one
        }
        var base = self.rem(modulus)
        if base.is_neg() {
            base = base.add(modulus)
        }
        var res = BigInt.one()
        let nbits = exp.bit_len()
        var bi: i64 = 0
        while bi < nbits {
            if exp.bit_at(bi) != 0 {
                res = res.mul(base).rem(modulus)
            }
            bi += 1
            if bi < nbits {
                base = base.mul(base).rem(modulus)
            }
        }
        res
    }

    /// Returns the non-negative greatest common divisor `gcd(|self|, |other|)`.
    pub fn gcd(self, other: BigInt) -> BigInt {
        var a = self.abs()
        var b = other.abs()
        while !b.is_zero() {
            let r = a.rem(b)
            a = b
            b = r
        }
        a
    }

    /// Returns the non-negative least common multiple `lcm(|self|, |other|)` (`0` if either is `0`).
    pub fn lcm(self, other: BigInt) -> BigInt {
        if self.is_zero() || other.is_zero() {
            return BigInt.zero()
        }
        let g = self.gcd(other)
        self.abs().div(g).mul(other.abs())
    }

    /// Returns bit `idx` (`0` or `1`) of `|self|` (`0` if `idx < 0` or `idx >= bit_len()`).
    pub fn bit_at(self, idx: i64) -> i64 {
        if idx < 0 { return 0 }
        let li = idx / 30
        if li >= self.limbs.len() { return 0 }
        let bo = idx - li * 30
        (self.limbs[li] >> bo) & 1
    }

    /// Shifts `self` left by `shift_bits` bits (`self * 2^shift_bits`).
    pub fn shl(self, shift_bits: i64) -> BigInt {
        if shift_bits <= 0 || self.is_zero() {
            return self.clone()
        }
        let n = self.limbs.len()
        let lshift = shift_bits / 30
        let bshift = shift_bits - lshift * 30
        let rshift = 30 - bshift
        var res = BigInt { neg: self.neg, limbs: Vec.with_capacity(n + lshift + 1) }
        var out = res.limbs
        var zi: i64 = 0
        while zi < lshift {
            out.push(0)
            zi += 1
        }
        if bshift == 0 {
            var i: i64 = 0
            while i < n {
                out.push(self.limbs[i])
                i += 1
            }
        } else {
            var carry: i64 = 0
            var i: i64 = 0
            while i < n {
                let v = self.limbs[i]
                out.push(((v << bshift) & LIMB_MASK) | carry)
                carry = v >> rshift
                i += 1
            }
            if carry > 0 {
                out.push(carry)
            }
        }
        vec_trim(mut out)
        res
    }

    /// Arithmetic shift right by `shift_bits` bits (`floor(self / 2^shift_bits)`).
    pub fn shr(self, shift_bits: i64) -> BigInt {
        if shift_bits <= 0 || self.is_zero() {
            return self.clone()
        }
        let n = self.limbs.len()
        let lshift = shift_bits / 30
        let bshift = shift_bits - lshift * 30
        let lcomp = 30 - bshift

        // Track whether any shifted-out bit was non-zero (for negative floor rounding)
        var lost_bits = false
        if self.neg {
            var ci: i64 = 0
            let full_lim = if lshift < n { lshift } else { n }
            while ci < full_lim {
                if self.limbs[ci] != 0 {
                    lost_bits = true
                    break
                }
                ci += 1
            }
            if !lost_bits && lshift < n && bshift > 0 {
                let mask = (1 << bshift) - 1
                if (self.limbs[lshift] & mask) != 0 {
                    lost_bits = true
                }
            }
        }

        if lshift >= n {
            if self.neg {
                return BigInt.from_i64(-1)
            }
            return BigInt.zero()
        }

        let new_n = n - lshift
        var res = BigInt { neg: self.neg, limbs: Vec.with_capacity(new_n + 1) }
        var out = res.limbs
        if bshift == 0 {
            var i = lshift
            while i < n {
                out.push(self.limbs[i])
                i += 1
            }
        } else {
            var i = lshift
            while i < n - 1 {
                let lo = self.limbs[i] >> bshift
                let hi = (self.limbs[i + 1] << lcomp) & LIMB_MASK
                out.push(lo | hi)
                i += 1
            }
            out.push(self.limbs[n - 1] >> bshift)
        }
        vec_trim(mut out)
        if self.neg && lost_bits {
            vec_inc_one(mut out)
        }
        if out.len() == 0 { res.neg = false }
        res
    }

    /// Bitwise AND (`self & other`) with two's-complement semantics for negative integers.
    pub fn bit_and(self, other: BigInt) -> BigInt {
        bitwise_op_impl(self, other, 0)
    }

    /// Bitwise OR (`self | other`) with two's-complement semantics for negative integers.
    pub fn bit_or(self, other: BigInt) -> BigInt {
        bitwise_op_impl(self, other, 1)
    }

    /// Bitwise XOR (`self ^ other`) with two's-complement semantics for negative integers.
    pub fn bit_xor(self, other: BigInt) -> BigInt {
        bitwise_op_impl(self, other, 2)
    }
}

// ===========================================================================
// Module-Level Convenience Constructors
// ===========================================================================

/// Returns `BigInt.zero()`.
pub fn zero() -> BigInt { BigInt.zero() }

/// Returns `BigInt.one()`.
pub fn one() -> BigInt { BigInt.one() }

/// Constructs a `BigInt` from `i64`.
pub fn from_i64(v: i64) -> BigInt { BigInt.from_i64(v) }

/// Parses a `BigInt` from decimal, `0x` hex, `0b` binary, or `0o` octal string.
pub fn from_str(s: str) -> BigInt { BigInt.from_str(s) }

/// Constructs an unsigned `BigInt` from big-endian bytes.
pub fn from_be_bytes(b: Bytes) -> BigInt { BigInt.from_be_bytes(b) }

/// Computes `gcd(|a|, |b|)`.
pub fn gcd(a: BigInt, b: BigInt) -> BigInt { a.gcd(b) }

/// Returns `a + b` (module-level helper usable on immutable `let` bindings).
pub fn add(a: BigInt, b: BigInt) -> BigInt {
    add_signed(a, b, b.neg)
}

/// Returns `a - b`.
pub fn sub(a: BigInt, b: BigInt) -> BigInt { a.sub(b) }

/// Returns `a * b`.
pub fn mul(a: BigInt, b: BigInt) -> BigInt { a.mul(b) }
