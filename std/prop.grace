//! Grace Property-Based Testing with Choice-Tape Shrinking (`std.prop`).
//!
//! Hypothesis / Blood `std.Tape`-inspired deterministic property testing:
//! - `Tape`: deterministic `xorshift64*` / `splitmix64` PRNG backed by a
//!   recordable choice stream (`Vec[i64]`) with seamless replay mode.
//! - Generators: `pick`, `range`, `bool`, `ascii_str`, `vec_i64`, `bytes`, `choice_idx`.
//! - Automatic shortlex choice-tape shrinking on failure:
//!   suffix truncation, chunk deletion, length-decrement + element deletion,
//!   chunk zeroing, non-monotonic-safe binary search toward 0, and inversion swaps.
//! - Reproducible `--seed` / `GRACE_PROP_SEED` support and `prop.replay(...)`.

use std.bits
use std.io
use std.str
use std.sys

// Printable ASCII alphabet ordered so choice `0` shrinks toward `'a'`,
// followed by lowercase, digits, uppercase, space, and punctuation (95 chars).
const ASCII_ALPHABET: str = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ !\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"
const ASCII_ALPHABET_LEN: i64 = 95

const DEFAULT_MAX_SHRINK_EVALS: i64 = 4096

fn prop_take_vec(take v: Vec[i64]) -> Vec[i64] { v }

fn prop_clone_vec(src: Vec[i64]) -> Vec[i64] {
    let n = src.len()
    var out = Vec[i64].with_capacity(n)
    var i: i64 = 0
    while i < n {
        out.push(src[i])
        i += 1
    }
    out
}

/// Pure SplitMix64 64-bit mixer used to derive per-trial seeds and initialize PRNG state.
@inline
pub fn splitmix64(x: i64) -> i64 {
    let z = bits.add_wrap(x, 0x9E3779B97F4A7C15)
    let a = bits.mul_wrap(z ^ bits.lshr(z, 30), 0xBF58476D1CE4E5B9)
    let b = bits.mul_wrap(a ^ bits.lshr(a, 27), 0x94D049BB133111EB)
    b ^ bits.lshr(b, 31)
}

fn prop_hash_name(name: str) -> i64 {
    var h: i64 = -3750763034362895579 // FNV-1a 64-bit offset basis
    let n = str.len(name)
    var i: i64 = 0
    while i < n {
        h = bits.mul_wrap(h ^ str.byte_at(name, i), 1099511628211)
        i += 1
    }
    splitmix64(h)
}

/// Parses `--seed <N>` or `--seed=<N>` from process CLI arguments, falling back
/// to the `GRACE_PROP_SEED` environment variable, or `default_seed` if unset.
pub fn parse_seed_flag(default_seed: i64) -> i64 {
    let argc = sys.argc()
    var i: i64 = 1
    while i < argc {
        let a = sys.arg(i)
        if str.eq(a, "--seed") && i + 1 < argc {
            let v = sys.arg(i + 1)
            if str.len(v) > 0 {
                return str.parse_i64_or(v, default_seed)
            }
        }
        if str.starts_with(a, "--seed=") {
            let v = str.slice(a, 7, str.len(a))
            if str.len(v) > 0 {
                return str.parse_i64_or(v, default_seed)
            }
        }
        i += 1
    }
    let env_seed = sys.env("GRACE_PROP_SEED")
    if str.len(env_seed) > 0 {
        return str.parse_i64_or(env_seed, default_seed)
    }
    default_seed
}

/// Deterministic record/replay choice tape backed by `xorshift64*` + `splitmix64`.
///
/// Every generator method draws non-negative bounded integers through `pick`,
/// recording the exact choice sequence in `choices` so the shrinker operates
/// directly on the choice tape independently of the user's data types.
pub struct Tape {
    pub seed_val: i64,
    pub rng_state: i64,
    pub replaying: bool,
    pub pos: i64,
    pub choices: Vec[i64],
    pub replay_choices: Vec[i64],
}

impl Tape {
    /// Creates a generating tape deterministically seeded from `seed`.
    pub fn from_seed(seed: i64) -> Tape {
        var st = splitmix64(seed)
        if st == 0 { st = 0x9E3779B97F4A7C15 }
        Tape {
            seed_val: seed,
            rng_state: st,
            replaying: false,
            pos: 0,
            choices: Vec[i64].with_capacity(16),
            replay_choices: Vec[i64].new(),
        }
    }

    /// Creates a replay tape that feeds recorded `choices` back to the property.
    pub fn from_choices(choices: Vec[i64]) -> Tape {
        Tape {
            seed_val: 0,
            rng_state: 0x9E3779B97F4A7C15,
            replaying: true,
            pos: 0,
            choices: Vec[i64].with_capacity(choices.len()),
            replay_choices: prop_clone_vec(choices),
        }
    }

    pub fn __drop(mut self) {
        let _c = prop_take_vec(take self.choices)
        let _r = prop_take_vec(take self.replay_choices)
    }

    /// Advances the internal `xorshift64*` state and returns a 64-bit pseudorandom word.
    @inline
    pub fn next_u64(mut self) -> i64 {
        var x = self.rng_state
        x = x ^ bits.lshr(x, 12)
        x = x ^ (x << 25)
        x = x ^ bits.lshr(x, 27)
        self.rng_state = x
        bits.mul_wrap(x, 0x2545F4914F6CDD1D)
    }

    /// Draws an integer `r` with `0 <= r < bound` (returns `0` if `bound <= 1`).
    pub fn pick(mut self, bound: i64) -> i64 {
        if bound <= 1 {
            return 0
        }
        var val: i64 = 0
        if self.replaying {
            if self.pos < self.replay_choices.len() {
                let raw = self.replay_choices[self.pos]
                self.pos += 1
                if raw <= 0 {
                    val = 0
                } else if raw >= bound {
                    val = bits.urem(raw, bound)
                } else {
                    val = raw
                }
            } else {
                val = 0
            }
        } else {
            let u = self.next_u64()
            val = bits.urem(u, bound)
        }
        self.choices.push(val)
        val
    }

    /// Draws an integer `r` in the inclusive interval `[lo, hi]` (`lo <= r <= hi`).
    ///
    /// Maps choices bijectively so shrinking choices toward `0` shrinks `r`
    /// toward `0` (when `lo <= 0 <= hi`), `lo` (when `lo > 0`), or `hi` (when `hi < 0`).
    pub fn range(mut self, lo: i64, hi: i64) -> i64 {
        if lo >= hi {
            return lo
        }
        let span = bits.sub_wrap(hi, lo)
        if bits.uge(span, 0x7FFFFFFFFFFFFFFF) {
            // Very wide 64-bit interval: combine two half-range picks cleanly.
            let half = bits.lshr(span, 1)
            let p0 = self.pick(half)
            let p1 = self.pick(bits.sub_wrap(span, half) + 1)
            return bits.add_wrap(lo, bits.add_wrap(p0, p1))
        }
        let bound = span + 1
        let c = self.pick(bound)
        if lo >= 0 {
            return lo + c
        }
        if hi < 0 {
            return hi - c
        }
        // lo < 0 && hi >= 0: interleave 0, +1, -1, +2, -2, ...
        if c == 0 {
            return 0
        }
        let pos_max = hi
        let neg_max = bits.sub_wrap(0, lo)
        let m = if bits.ult(pos_max, neg_max) { pos_max } else { neg_max }
        let two_m = bits.add_wrap(m, m)
        if bits.ule(c, two_m) {
            if (c & 1) == 1 {
                return bits.lshr(bits.add_wrap(c, 1), 1)
            }
            return bits.sub_wrap(0, bits.lshr(c, 1))
        }
        let rem = bits.sub_wrap(c, two_m)
        if bits.ugt(pos_max, neg_max) {
            return bits.add_wrap(m, rem)
        }
        bits.sub_wrap(0, bits.add_wrap(m, rem))
    }

    /// Draws a boolean (`false` shrinks before `true`).
    pub fn bool(mut self) -> bool {
        self.pick(2) != 0
    }

    /// Draws a printable ASCII string of length `0..=max_len`.
    pub fn ascii_str(mut self, max_len: i64) -> str {
        if max_len <= 0 {
            return ""
        }
        let n = self.pick(max_len + 1)
        var sb = StringBuilder.with_capacity(n)
        var i: i64 = 0
        while i < n {
            let ci = self.pick(ASCII_ALPHABET_LEN)
            sb.push_byte(str.byte_at(ASCII_ALPHABET, ci))
            i += 1
        }
        sb.finish()
    }

    /// Draws a `Vec[i64]` of length `0..=max_len` with elements in `[lo, hi]`.
    pub fn vec_i64(mut self, max_len: i64, lo: i64, hi: i64) -> Vec[i64] {
        if max_len <= 0 {
            return Vec[i64].new()
        }
        let n = self.pick(max_len + 1)
        var out = Vec[i64].with_capacity(n)
        var i: i64 = 0
        while i < n {
            out.push(self.range(lo, hi))
            i += 1
        }
        out
    }

    /// Draws a `Bytes` buffer of length `0..=max_len`.
    pub fn bytes(mut self, max_len: i64) -> Bytes {
        if max_len <= 0 {
            return Bytes.new()
        }
        let n = self.pick(max_len + 1)
        var out = Bytes.with_capacity(n)
        var i: i64 = 0
        while i < n {
            out.push(self.pick(256))
            i += 1
        }
        out
    }

    /// Returns the number of choices recorded so far.
    pub fn choices_len(self) -> i64 {
        self.choices.len()
    }

    /// Returns the `idx`-th recorded choice (or `0` if out of range).
    pub fn choice_at(self, idx: i64) -> i64 {
        if idx < 0 || idx >= self.choices.len() { return 0 }
        self.choices[idx]
    }
}

/// Structured outcome of a property-based test run.
pub struct PropResult {
    pub passed: bool,
    pub trials: i64,
    pub seed: i64,
    pub original_choices: Vec[i64],
    pub shrunk_choices: Vec[i64],
    pub shrink_steps: i64,
}

impl PropResult {
    pub fn __drop(mut self) {
        let _o = prop_take_vec(take self.original_choices)
        let _s = prop_take_vec(take self.shrunk_choices)
    }
}

/// Formats a choice vector as `"[c0, c1, ...]"`.
pub fn format_choices(choices: Vec[i64]) -> str {
    var sb = StringBuilder.with_capacity(choices.len() * 4 + 2)
    sb.push_byte(91) // '['
    let n = choices.len()
    var i: i64 = 0
    while i < n {
        if i > 0 { sb.push_str(", ") }
        sb.push_i64(choices[i])
        i += 1
    }
    sb.push_byte(93) // ']'
    sb.finish()
}

/// Formats a human-readable failure report including replay seed and shrunk tape.
pub fn format_failure(name: str, res: PropResult) -> str {
    var sb = StringBuilder.with_capacity(256)
    sb.push_str("property `")
    sb.push_str(name)
    sb.push_str("` failed after ")
    sb.push_i64(res.trials)
    sb.push_str(" trial(s) (replay with --seed ")
    sb.push_i64(res.seed)
    sb.push_str(")\n  original choices: ")
    sb.push_str(format_choices(res.original_choices))
    sb.push_str("\n  shrunk choices:   ")
    sb.push_str(format_choices(res.shrunk_choices))
    sb.push_str(" (")
    sb.push_i64(res.shrink_steps)
    sb.push_str(" shrink step(s))")
    sb.finish()
}

// Strict shortlex comparison: returns true iff `a` is strictly smaller than `b`.
// Shortlex is a well-ordering on non-negative integer sequences, guaranteeing termination.
fn shortlex_lt(a: Vec[i64], b: Vec[i64]) -> bool {
    let na = a.len()
    let nb = b.len()
    if na != nb { return na < nb }
    var i: i64 = 0
    while i < na {
        if a[i] != b[i] { return a[i] < b[i] }
        i += 1
    }
    false
}

fn replace_vec(mut dst: Vec[i64], src: Vec[i64]) {
    dst.clear()
    let n = src.len()
    var i: i64 = 0
    while i < n {
        dst.push(src[i])
        i += 1
    }
}

// Evaluates candidate tape `cand` against property `f`.
// If `f` still fails AND the canonical consumed choice stream is strictly smaller
// than `best` in shortlex order, updates `best` in place and returns `true`.
fn try_shrink_candidate(
    cand: Vec[i64],
    f: fn(mut Tape) -> bool,
    mut best: Vec[i64],
    mut stats: Vec[i64],
) -> bool {
    if stats[0] >= DEFAULT_MAX_SHRINK_EVALS {
        return false
    }
    stats[0] = stats[0] + 1
    var tape = Tape.from_choices(cand)
    let ok = f(mut tape)
    if ok {
        return false
    }
    if shortlex_lt(tape.choices, best) {
        replace_vec(mut best, tape.choices)
        stats[1] = stats[1] + 1
        return true
    }
    false
}

fn make_deleted_slice(src: Vec[i64], del_start: i64, del_len: i64) -> Vec[i64] {
    let n = src.len()
    var out = Vec[i64].with_capacity(if n > del_len { n - del_len } else { 0 })
    var i: i64 = 0
    while i < del_start && i < n {
        out.push(src[i])
        i += 1
    }
    i = del_start + del_len
    while i < n {
        out.push(src[i])
        i += 1
    }
    out
}

fn make_zeroed_slice(src: Vec[i64], z_start: i64, z_len: i64) -> Vec[i64] {
    let n = src.len()
    var out = prop_clone_vec(src)
    var i = z_start
    let end = z_start + z_len
    while i < end && i < n {
        out[i] = 0
        i += 1
    }
    out
}

// Shrinks `best` in place using Hypothesis-style multi-pass choice-tape reduction.
// Returns total accepted shrink steps.
fn shrink_choices(f: fn(mut Tape) -> bool, mut best: Vec[i64]) -> i64 {
    // stats[0] = evals used, stats[1] = accepted shrink steps
    var stats = Vec[i64].with_capacity(2)
    stats.push(0)
    stats.push(0)

    // First, try empty tape immediately (handles 0-choice or constant-fail bugs).
    if best.len() > 0 {
        let empty = Vec[i64].new()
        let _ = try_shrink_candidate(empty, f, mut best, mut stats)
    }

    var progress = true
    while progress && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
        progress = false

        // Pass 1: Drop suffix chunks (binary-halving truncation toward prefix).
        var n = best.len()
        if n > 1 {
            var k: i64 = 1
            while k < best.len() && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
                let cand = make_deleted_slice(best, k, best.len() - k)
                if try_shrink_candidate(cand, f, mut best, mut stats) {
                    progress = true
                    break
                }
                k = k * 2
            }
        }

        // Pass 2: Delete contiguous chunks (size = 8, 4, 2, 1).
        var chunk: i64 = 8
        while chunk >= 1 && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
            var i: i64 = 0
            while i + chunk <= best.len() && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
                let cand = make_deleted_slice(best, i, chunk)
                if try_shrink_candidate(cand, f, mut best, mut stats) {
                    progress = true
                } else {
                    i += 1
                }
            }
            chunk = chunk / 2
        }

        // Pass 3: Length-prefix decrement + single element deletion.
        // Shrinks `vec_i64` / `ascii_str` by removing an arbitrary element `j`
        // while decrementing its preceding length choice `p` by 1.
        var p: i64 = 0
        while p < best.len() && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
            let plen = best[p]
            if plen > 0 && plen <= 256 {
                var j = p + 1
                var limit = p + plen + 1
                if limit > best.len() { limit = best.len() }
                while j < limit && j < best.len() && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
                    var cand = make_deleted_slice(best, j, 1)
                    if p < cand.len() && cand[p] > 0 {
                        cand[p] = cand[p] - 1
                        if try_shrink_candidate(cand, f, mut best, mut stats) {
                            progress = true
                            limit = p + best[p] + 1
                            if limit > best.len() { limit = best.len() }
                            continue
                        }
                    }
                    j += 1
                }
            }
            p += 1
        }

        // Pass 4: Zero out contiguous chunks (size = 8, 4, 2).
        var zchunk: i64 = 8
        while zchunk >= 2 && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
            var i: i64 = 0
            while i + zchunk <= best.len() && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
                var any_nz = false
                var k = i
                while k < i + zchunk {
                    if best[k] != 0 { any_nz = true; break }
                    k += 1
                }
                if any_nz {
                    let cand = make_zeroed_slice(best, i, zchunk)
                    if try_shrink_candidate(cand, f, mut best, mut stats) {
                        progress = true
                    }
                }
                i += zchunk
            }
            zchunk = zchunk / 2
        }

        // Pass 5: Shrink each individual choice toward 0.
        // Tries 0, 1, 2 directly (handles non-monotonic predicates such as
        // `rows / 25 * 25 >= rows` immediately), then binary searches with
        // `mid` and `mid - 1` probes so modular holes don't trap shrinking.
        var idx: i64 = 0
        while idx < best.len() && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
            let orig_v = best[idx]
            if orig_v > 0 {
                // Direct small canonical probes: 0, 1, 2
                var probe: i64 = 0
                var hit_small = false
                while probe <= 2 && probe < best[idx] && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
                    var cand = prop_clone_vec(best)
                    cand[idx] = probe
                    if try_shrink_candidate(cand, f, mut best, mut stats) {
                        progress = true
                        hit_small = true
                        break
                    }
                    probe += 1
                }

                // Non-monotonic-aware binary search between lo (last passing) and hi (current failing)
                if !hit_small && idx < best.len() && best[idx] > 2 {
                    var lo: i64 = 2
                    var hi = best[idx]
                    while lo + 1 < hi && idx < best.len() && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
                        let mid = lo + (hi - lo) / 2
                        var cand = prop_clone_vec(best)
                        cand[idx] = mid
                        if try_shrink_candidate(cand, f, mut best, mut stats) {
                            progress = true
                            if idx >= best.len() { break }
                            hi = best[idx]
                        } else if mid - 1 > lo {
                            var cand2 = prop_clone_vec(best)
                            cand2[idx] = mid - 1
                            if try_shrink_candidate(cand2, f, mut best, mut stats) {
                                progress = true
                                if idx >= best.len() { break }
                                hi = best[idx]
                            } else {
                                lo = mid
                            }
                        } else {
                            lo = mid
                        }
                    }
                }

                // Final step-down by 1 if still > 0
                if idx < best.len() && best[idx] > 0 && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
                    var cand = prop_clone_vec(best)
                    cand[idx] = best[idx] - 1
                    if try_shrink_candidate(cand, f, mut best, mut stats) {
                        progress = true
                    }
                }
            }
            idx += 1
        }

        // Pass 6: Sort adjacent inversions to produce canonical minimal counterexamples.
        var si: i64 = 0
        while si + 1 < best.len() && stats[0] < DEFAULT_MAX_SHRINK_EVALS {
            if best[si] > best[si + 1] {
                var cand = prop_clone_vec(best)
                let tmp = cand[si]
                cand[si] = cand[si + 1]
                cand[si + 1] = tmp
                if try_shrink_candidate(cand, f, mut best, mut stats) {
                    progress = true
                }
            }
            si += 1
        }
    }

    stats[1]
}

/// Runs `trials` randomized property trials seeded deterministically from `seed`.
/// On the first failure, automatically shrinks the choice tape to a minimal
/// counterexample and returns a structured `PropResult`.
pub fn check_with_seed(name: str, seed: i64, trials: i64, f: fn(mut Tape) -> bool) -> PropResult {
    let total = if trials < 1 { 1 } else { trials }
    var t: i64 = 0
    while t < total {
        let trial_seed = splitmix64(seed ^ bits.mul_wrap(t + 1, 0x9E3779B97F4A7C15))
        var tape = Tape.from_seed(trial_seed)
        let ok = f(mut tape)
        if !ok {
            let orig = prop_clone_vec(tape.choices)
            var shrunk = prop_clone_vec(tape.choices)
            let steps = shrink_choices(f, mut shrunk)
            return PropResult {
                passed: false,
                trials: t + 1,
                seed: seed,
                original_choices: orig,
                shrunk_choices: shrunk,
                shrink_steps: steps,
            }
        }
        t += 1
    }
    PropResult {
        passed: true,
        trials: total,
        seed: seed,
        original_choices: Vec[i64].new(),
        shrunk_choices: Vec[i64].new(),
        shrink_steps: 0,
    }
}

/// Runs `trials` randomized property trials using `--seed` / `GRACE_PROP_SEED`
/// if provided, or a deterministic seed derived from `name`.
pub fn check(name: str, trials: i64, f: fn(mut Tape) -> bool) -> PropResult {
    let seed = parse_seed_flag(prop_hash_name(name))
    check_with_seed(name, seed, trials, f)
}

/// Replays a previously recorded (or shrunk) choice tape directly against `f`.
pub fn replay(name: str, choices: Vec[i64], f: fn(mut Tape) -> bool) -> bool {
    let _ = name
    var tape = Tape.from_choices(choices)
    f(mut tape)
}

/// Runs `check(name, trials, f)` and traps with a detailed failure + replay
/// seed + shrunk counterexample report if any trial fails.
pub fn assert_holds(name: str, trials: i64, f: fn(mut Tape) -> bool) {
    let seed = parse_seed_flag(prop_hash_name(name))
    let res = check_with_seed(name, seed, trials, f)
    if !res.passed {
        let msg = format_failure(name, res)
        io.eprintln(msg)
        assert(false, msg)
    }
}

/// Runs `check_with_seed(name, seed, trials, f)` and traps with a detailed failure
/// report on counterexample.
pub fn assert_holds_with_seed(name: str, seed: i64, trials: i64, f: fn(mut Tape) -> bool) {
    let res = check_with_seed(name, seed, trials, f)
    if !res.passed {
        let msg = format_failure(name, res)
        io.eprintln(msg)
        assert(false, msg)
    }
}
