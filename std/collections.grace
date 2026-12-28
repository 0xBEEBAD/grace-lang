//! Grace High-Performance Zero-RC Collections (`std.collections`).
//!
//! All collections are uniquely owned with deterministic RAII scope-exit drops
//! and zero hidden reference counting or implicit clones:
//! - `HashMap`     : 16-way SSE2 SwissTable open-addressing map (`i64 -> i64`, WyHash)
//! - `SecureMap`   : 16-way SSE2 SwissTable with keyed SipHash-1-3 (DoS-resistant)
//! - `HashSet`     : 16-way SSE2 SwissTable set (`i64`)
//! - `StrMap`      : String-keyed 16-way SSE2 SwissTable (`str -> i64`)
//! - `Dict`        : String-to-string 16-way SSE2 SwissTable (`str -> str`)
//! - `Deque`       : Power-of-2 ring buffer (`push/pop` both ends in O(1))
//! - `BinaryHeap`  : Cache-friendly 4-ary max-heap (`push`, `pop`, `peek`)

/// 16-way SSE2 SwissTable open-addressing map from `i64` to `i64` using WyHash (RAII-freed).
pub struct HashMap

impl HashMap {
    /// Creates an empty `HashMap`.
    pub fn new() -> HashMap
    /// Creates an empty `HashMap` pre-sized for `cap` entries.
    pub fn with_capacity(cap: i64) -> HashMap
    /// Inserts or overwrites `key -> val`.
    pub fn insert(mut self, key: i64, val: i64)
    /// Returns the value for `key`, or `default_val` if absent.
    pub fn get_or(self, key: i64, default_val: i64) -> i64
    /// Returns `true` if `key` is present.
    pub fn contains(self, key: i64) -> bool
    /// Removes `key`; returns `true` if it was present.
    pub fn remove(mut self, key: i64) -> bool
    /// Returns the number of entries in the map.
    pub fn len(self) -> i64
    /// Returns `true` if the map has zero entries.
    pub fn is_empty(self) -> bool
    /// Removes all entries while retaining allocated capacity.
    pub fn clear(mut self)
    /// Returns the sum of all stored values.
    pub fn sum_values(self) -> i64
}

/// DoS-resistant 16-way SSE2 SwissTable map (`i64 -> i64`) using keyed SipHash-1-3 (RAII-freed).
pub struct SecureMap

impl SecureMap {
    /// Creates an empty `SecureMap` with a fresh random SipHash key.
    pub fn new() -> SecureMap
    /// Creates an empty `SecureMap` pre-sized for `cap` entries.
    pub fn with_capacity(cap: i64) -> SecureMap
    /// Inserts or overwrites `key -> val`.
    pub fn insert(mut self, key: i64, val: i64)
    /// Returns the value for `key`, or `default_val` if absent.
    pub fn get_or(self, key: i64, default_val: i64) -> i64
    /// Returns `true` if `key` is present.
    pub fn contains(self, key: i64) -> bool
    /// Removes `key`; returns `true` if it was present.
    pub fn remove(mut self, key: i64) -> bool
    /// Returns the number of entries in the map.
    pub fn len(self) -> i64
    /// Returns `true` if the map has zero entries.
    pub fn is_empty(self) -> bool
    /// Removes all entries while retaining allocated capacity.
    pub fn clear(mut self)
    /// Returns the sum of all stored values.
    pub fn sum_values(self) -> i64
}

/// 16-way SSE2 SwissTable set of `i64` keys (RAII-freed).
pub struct HashSet

impl HashSet {
    /// Creates an empty `HashSet`.
    pub fn new() -> HashSet
    /// Creates an empty `HashSet` pre-sized for `cap` elements.
    pub fn with_capacity(cap: i64) -> HashSet
    /// Inserts `key`; returns `true` if `key` was newly added.
    pub fn insert(mut self, key: i64) -> bool
    /// Returns `true` if `key` is in the set.
    pub fn contains(self, key: i64) -> bool
    /// Removes `key`; returns `true` if it was present.
    pub fn remove(mut self, key: i64) -> bool
    /// Returns the number of elements in the set.
    pub fn len(self) -> i64
    /// Removes all elements while retaining allocated capacity.
    pub fn clear(mut self)
}

/// String-keyed 16-way SSE2 SwissTable map (`str -> i64`, RAII-freed).
pub struct StrMap

impl StrMap {
    /// Creates an empty `StrMap`.
    pub fn new() -> StrMap
    /// Creates an empty `StrMap` pre-sized for `cap` entries.
    pub fn with_capacity(cap: i64) -> StrMap
    /// Inserts or overwrites `key -> val`.
    pub fn insert(mut self, key: str, val: i64)
    /// Returns the value for `key`, or `default_val` if absent.
    pub fn get_or(self, key: str, default_val: i64) -> i64
    /// Returns `true` if `key` is present.
    pub fn contains(self, key: str) -> bool
    /// Removes `key`; returns `true` if it was present.
    pub fn remove(mut self, key: str) -> bool
    /// Returns the number of entries in the map.
    pub fn len(self) -> i64
    /// Removes all entries while retaining allocated capacity.
    pub fn clear(mut self)
}

/// String-to-string 16-way SSE2 SwissTable dictionary (`str -> str`, RAII-freed).
pub struct Dict

impl Dict {
    /// Creates an empty `Dict`.
    pub fn new() -> Dict
    /// Creates an empty `Dict` pre-sized for `cap` entries.
    pub fn with_capacity(cap: i64) -> Dict
    /// Inserts or overwrites `key -> val`.
    pub fn set(mut self, key: str, val: str)
    /// Returns the value for `key`, or `""` if absent.
    pub fn get(self, key: str) -> str
    /// Returns the value for `key`, or `default_val` if absent.
    pub fn get_or(self, key: str, default_val: str) -> str
    /// Returns `true` if `key` is present.
    pub fn contains(self, key: str) -> bool
    /// Removes `key`; returns `true` if it was present.
    pub fn remove(mut self, key: str) -> bool
    /// Returns the number of entries in the dictionary.
    pub fn len(self) -> i64
    /// Returns `true` if the dictionary has zero entries.
    pub fn is_empty(self) -> bool
    /// Returns all keys currently in the dictionary as a `StrVec`.
    pub fn keys(self) -> StrVec
    /// Removes all entries while retaining allocated capacity.
    pub fn clear(mut self)
}

/// Power-of-2 ring-buffer double-ended queue of `i64` values with O(1) push/pop at both ends (RAII-freed).
pub struct Deque

impl Deque {
    /// Creates an empty `Deque`.
    pub fn new() -> Deque
    /// Creates an empty `Deque` pre-allocated for `cap` elements.
    pub fn with_capacity(cap: i64) -> Deque
    /// Appends `val` to the back of the deque.
    pub fn push_back(mut self, val: i64)
    /// Prepends `val` to the front of the deque.
    pub fn push_front(mut self, val: i64)
    /// Removes and returns the back element.
    pub fn pop_back(mut self) -> i64
    /// Removes and returns the front element.
    pub fn pop_front(mut self) -> i64
    /// Returns the front element without removing it.
    pub fn peek_front(self) -> i64
    /// Returns the back element without removing it.
    pub fn peek_back(self) -> i64
    /// Returns the number of elements in the deque.
    pub fn len(self) -> i64
    /// Removes all elements while retaining allocated capacity.
    pub fn clear(mut self)
}

/// Cache-friendly 4-ary max-heap priority queue of `i64` values (RAII-freed).
pub struct BinaryHeap

impl BinaryHeap {
    /// Creates an empty `BinaryHeap`.
    pub fn new() -> BinaryHeap
    /// Creates an empty `BinaryHeap` pre-allocated for `cap` elements.
    pub fn with_capacity(cap: i64) -> BinaryHeap
    /// Pushes `val` onto the heap.
    pub fn push(mut self, val: i64)
    /// Removes and returns the maximum element.
    pub fn pop(mut self) -> i64
    /// Returns the maximum element without removing it.
    pub fn peek(self) -> i64
    /// Returns the number of elements in the heap.
    pub fn len(self) -> i64
    /// Removes all elements while retaining allocated capacity.
    pub fn clear(mut self)
}

/// Sums all `i64` elements in `v` (DBM proves loop bounds for AVX2 vectorization).
pub fn sum_i64(v: Vec[i64]) -> i64 {
    var acc: i64 = 0
    for i in 0..v.len() {
        acc += v[i]
    }
    acc
}

/// Returns the minimum value in non-empty `v`, or `default_val` if empty.
pub fn min_i64(v: Vec[i64], default_val: i64) -> i64 {
    let n = v.len()
    if n == 0 {
        return default_val
    }
    var m = v[0]
    for i in 1..n {
        if v[i] < m {
            m = v[i]
        }
    }
    m
}

/// Returns the maximum value in non-empty `v`, or `default_val` if empty.
pub fn max_i64(v: Vec[i64], default_val: i64) -> i64 {
    let n = v.len()
    if n == 0 {
        return default_val
    }
    var m = v[0]
    for i in 1..n {
        if v[i] > m {
            m = v[i]
        }
    }
    m
}

/// Reverses `v` in place in O(n) time and O(1) memory.
pub fn reverse(mut v: Vec[i64]) {
    let n = v.len()
    if n <= 1 {
        return
    }
    var lo: i64 = 0
    var hi: i64 = n - 1
    while lo < hi {
        let tmp = v[lo]
        v[lo] = v[hi]
        v[hi] = tmp
        lo += 1
        hi -= 1
    }
}
