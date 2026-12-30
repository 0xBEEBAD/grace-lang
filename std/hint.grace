//! Optimization and hardware hints for native Grace and WebAssembly.

/// Returns `cond` unchanged. A branch using this result favors the true
/// path when the compiler lays out basic blocks.
@inline
pub fn likely(cond: bool) -> bool {
    __rt.hint_likely(cond)
}

/// Returns `cond` unchanged and favors the false path for branch layout.
@inline
pub fn unlikely(cond: bool) -> bool {
    __rt.hint_unlikely(cond)
}

/// States that `cond` is always true here. Development builds trap on false.
/// Optimized builds may remove the check and simplify subsequent tests using
/// this guarantee. Validate untrusted inputs separately before using assume.
@inline
pub fn assume(cond: bool) {
    __rt.hint_assume(cond)
}

/// Returns `x` while keeping its value opaque to the Grace optimizer. Use
/// `black_box(input)` to hide a known benchmark input, or wrap a computation
/// to retain it even when its result is unused. This is a compiler hint,
/// with no hardware memory fence or guarantee about a downstream Wasm JIT.
@inline
pub fn black_box(x: i64) -> i64 {
    __rt.hint_black_box(x)
}

/// Issues a non-faulting read cache prefetch for `buf` at byte offset `off`.
@inline
pub fn prefetch_read(buf: Bytes, off: i64) {
    __rt.hint_prefetch_read(buf, off)
}

/// Issues a non-faulting write cache prefetch for `buf` at byte offset `off`.
@inline
pub fn prefetch_write(buf: Bytes, off: i64) {
    __rt.hint_prefetch_write(buf, off)
}

/// Issues a non-faulting read cache prefetch for `Vec[f32]` at element index `idx`.
@inline
pub fn prefetch_vec_f32(v: Vec[f32], idx: i64) {
    __rt.hint_prefetch_vec_f32(v, idx)
}

/// Issues a non-faulting read cache prefetch for `Vec[u32]` at element index `idx`.
@inline
pub fn prefetch_vec_u32(v: Vec[u32], idx: i64) {
    __rt.hint_prefetch_vec_u32(v, idx)
}

/// Issues a non-faulting read cache prefetch for `Vec[i64]` at element index `idx`.
@inline
pub fn prefetch_vec_i64(v: Vec[i64], idx: i64) {
    __rt.hint_prefetch_vec_i64(v, idx)
}

/// Signals a busy-wait spin loop iteration.
@inline
pub fn spin_loop() {
    __rt.hint_spin_loop()
}
