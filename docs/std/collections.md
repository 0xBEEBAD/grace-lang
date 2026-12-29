# `collections`

```grace
use collections
```

Grace High-Performance Zero-RC Collections (`std.collections`).

All collections are uniquely owned with deterministic RAII scope-exit drops
and zero hidden reference counting or implicit clones:
- `HashMap`     : 16-way SSE2 SwissTable open-addressing map (`i64 -> i64`, WyHash)
- `SecureMap`   : 16-way SSE2 SwissTable with keyed SipHash-1-3 (DoS-resistant)
- `HashSet`     : 16-way SSE2 SwissTable set (`i64`)
- `StrMap`      : String-keyed 16-way SSE2 SwissTable (`str -> i64`)
- `Dict`        : String-to-string 16-way SSE2 SwissTable (`str -> str`)
- `Deque`       : Power-of-2 ring buffer (`push/pop` both ends in O(1))
- `BinaryHeap`  : Cache-friendly 4-ary max-heap (`push`, `pop`, `peek`)

## Types & Structs

### `HashMap`

```grace
pub struct HashMap
```

16-way SSE2 SwissTable open-addressing map from `i64` to `i64` using WyHash (RAII-freed).

### `SecureMap`

```grace
pub struct SecureMap
```

DoS-resistant 16-way SSE2 SwissTable map (`i64 -> i64`) using keyed SipHash-1-3 (RAII-freed).

### `HashSet`

```grace
pub struct HashSet
```

16-way SSE2 SwissTable set of `i64` keys (RAII-freed).

### `StrMap`

```grace
pub struct StrMap
```

String-keyed 16-way SSE2 SwissTable map (`str -> i64`, RAII-freed).

### `Dict`

```grace
pub struct Dict
```

String-to-string 16-way SSE2 SwissTable dictionary (`str -> str`, RAII-freed).

### `Deque`

```grace
pub struct Deque
```

Power-of-2 ring-buffer double-ended queue of `i64` values with O(1) push/pop at both ends (RAII-freed).

### `BinaryHeap`

```grace
pub struct BinaryHeap
```

Cache-friendly 4-ary max-heap priority queue of `i64` values (RAII-freed).

## Functions

### `sum_i64`

```grace
pub fn sum_i64(v: Vec[i64]) -> i64
```

Sums all `i64` elements in `v` (DBM proves loop bounds for AVX2 vectorization).

### `min_i64`

```grace
pub fn min_i64(v: Vec[i64], default_val: i64) -> i64
```

Returns the minimum value in non-empty `v`, or `default_val` if empty.

### `max_i64`

```grace
pub fn max_i64(v: Vec[i64], default_val: i64) -> i64
```

Returns the maximum value in non-empty `v`, or `default_val` if empty.

### `reverse`

```grace
pub fn reverse(mut v: Vec[i64])
```

Reverses `v` in place in O(n) time and O(1) memory.

## Methods

### `HashMap.new`

```grace
pub fn new() -> HashMap
```

Creates an empty `HashMap`.

### `HashMap.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> HashMap
```

Creates an empty `HashMap` pre-sized for `cap` entries.

### `HashMap.insert`

```grace
pub fn insert(mut self, key: i64, val: i64)
```

Inserts or overwrites `key -> val`.

### `HashMap.get_or`

```grace
pub fn get_or(self, key: i64, default_val: i64) -> i64
```

Returns the value for `key`, or `default_val` if absent.

### `HashMap.contains`

```grace
pub fn contains(self, key: i64) -> bool
```

Returns `true` if `key` is present.

### `HashMap.remove`

```grace
pub fn remove(mut self, key: i64) -> bool
```

Removes `key`; returns `true` if it was present.

### `HashMap.len`

```grace
pub fn len(self) -> i64
```

Returns the number of entries in the map.

### `HashMap.is_empty`

```grace
pub fn is_empty(self) -> bool
```

Returns `true` if the map has zero entries.

### `HashMap.clear`

```grace
pub fn clear(mut self)
```

Removes all entries while retaining allocated capacity.

### `HashMap.sum_values`

```grace
pub fn sum_values(self) -> i64
```

Returns the sum of all stored values.

### `SecureMap.new`

```grace
pub fn new() -> SecureMap
```

Creates an empty `SecureMap` with a fresh random SipHash key.

### `SecureMap.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> SecureMap
```

Creates an empty `SecureMap` pre-sized for `cap` entries.

### `SecureMap.insert`

```grace
pub fn insert(mut self, key: i64, val: i64)
```

Inserts or overwrites `key -> val`.

### `SecureMap.get_or`

```grace
pub fn get_or(self, key: i64, default_val: i64) -> i64
```

Returns the value for `key`, or `default_val` if absent.

### `SecureMap.contains`

```grace
pub fn contains(self, key: i64) -> bool
```

Returns `true` if `key` is present.

### `SecureMap.remove`

```grace
pub fn remove(mut self, key: i64) -> bool
```

Removes `key`; returns `true` if it was present.

### `SecureMap.len`

```grace
pub fn len(self) -> i64
```

Returns the number of entries in the map.

### `SecureMap.is_empty`

```grace
pub fn is_empty(self) -> bool
```

Returns `true` if the map has zero entries.

### `SecureMap.clear`

```grace
pub fn clear(mut self)
```

Removes all entries while retaining allocated capacity.

### `SecureMap.sum_values`

```grace
pub fn sum_values(self) -> i64
```

Returns the sum of all stored values.

### `HashSet.new`

```grace
pub fn new() -> HashSet
```

Creates an empty `HashSet`.

### `HashSet.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> HashSet
```

Creates an empty `HashSet` pre-sized for `cap` elements.

### `HashSet.insert`

```grace
pub fn insert(mut self, key: i64) -> bool
```

Inserts `key`; returns `true` if `key` was newly added.

### `HashSet.contains`

```grace
pub fn contains(self, key: i64) -> bool
```

Returns `true` if `key` is in the set.

### `HashSet.remove`

```grace
pub fn remove(mut self, key: i64) -> bool
```

Removes `key`; returns `true` if it was present.

### `HashSet.len`

```grace
pub fn len(self) -> i64
```

Returns the number of elements in the set.

### `HashSet.clear`

```grace
pub fn clear(mut self)
```

Removes all elements while retaining allocated capacity.

### `StrMap.new`

```grace
pub fn new() -> StrMap
```

Creates an empty `StrMap`.

### `StrMap.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> StrMap
```

Creates an empty `StrMap` pre-sized for `cap` entries.

### `StrMap.insert`

```grace
pub fn insert(mut self, key: str, val: i64)
```

Inserts or overwrites `key -> val`.

### `StrMap.get_or`

```grace
pub fn get_or(self, key: str, default_val: i64) -> i64
```

Returns the value for `key`, or `default_val` if absent.

### `StrMap.contains`

```grace
pub fn contains(self, key: str) -> bool
```

Returns `true` if `key` is present.

### `StrMap.remove`

```grace
pub fn remove(mut self, key: str) -> bool
```

Removes `key`; returns `true` if it was present.

### `StrMap.len`

```grace
pub fn len(self) -> i64
```

Returns the number of entries in the map.

### `StrMap.clear`

```grace
pub fn clear(mut self)
```

Removes all entries while retaining allocated capacity.

### `Dict.new`

```grace
pub fn new() -> Dict
```

Creates an empty `Dict`.

### `Dict.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> Dict
```

Creates an empty `Dict` pre-sized for `cap` entries.

### `Dict.set`

```grace
pub fn set(mut self, key: str, val: str)
```

Inserts or overwrites `key -> val`.

### `Dict.get`

```grace
pub fn get(self, key: str) -> str
```

Returns the value for `key`, or `""` if absent.

### `Dict.get_or`

```grace
pub fn get_or(self, key: str, default_val: str) -> str
```

Returns the value for `key`, or `default_val` if absent.

### `Dict.contains`

```grace
pub fn contains(self, key: str) -> bool
```

Returns `true` if `key` is present.

### `Dict.remove`

```grace
pub fn remove(mut self, key: str) -> bool
```

Removes `key`; returns `true` if it was present.

### `Dict.len`

```grace
pub fn len(self) -> i64
```

Returns the number of entries in the dictionary.

### `Dict.is_empty`

```grace
pub fn is_empty(self) -> bool
```

Returns `true` if the dictionary has zero entries.

### `Dict.keys`

```grace
pub fn keys(self) -> StrVec
```

Returns all keys currently in the dictionary as a `StrVec`.

### `Dict.clear`

```grace
pub fn clear(mut self)
```

Removes all entries while retaining allocated capacity.

### `Deque.new`

```grace
pub fn new() -> Deque
```

Creates an empty `Deque`.

### `Deque.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> Deque
```

Creates an empty `Deque` pre-allocated for `cap` elements.

### `Deque.push_back`

```grace
pub fn push_back(mut self, val: i64)
```

Appends `val` to the back of the deque.

### `Deque.push_front`

```grace
pub fn push_front(mut self, val: i64)
```

Prepends `val` to the front of the deque.

### `Deque.pop_back`

```grace
pub fn pop_back(mut self) -> i64
```

Removes and returns the back element.

### `Deque.pop_front`

```grace
pub fn pop_front(mut self) -> i64
```

Removes and returns the front element.

### `Deque.peek_front`

```grace
pub fn peek_front(self) -> i64
```

Returns the front element without removing it.

### `Deque.peek_back`

```grace
pub fn peek_back(self) -> i64
```

Returns the back element without removing it.

### `Deque.len`

```grace
pub fn len(self) -> i64
```

Returns the number of elements in the deque.

### `Deque.clear`

```grace
pub fn clear(mut self)
```

Removes all elements while retaining allocated capacity.

### `BinaryHeap.new`

```grace
pub fn new() -> BinaryHeap
```

Creates an empty `BinaryHeap`.

### `BinaryHeap.with_capacity`

```grace
pub fn with_capacity(cap: i64) -> BinaryHeap
```

Creates an empty `BinaryHeap` pre-allocated for `cap` elements.

### `BinaryHeap.push`

```grace
pub fn push(mut self, val: i64)
```

Pushes `val` onto the heap.

### `BinaryHeap.pop`

```grace
pub fn pop(mut self) -> i64
```

Removes and returns the maximum element.

### `BinaryHeap.peek`

```grace
pub fn peek(self) -> i64
```

Returns the maximum element without removing it.

### `BinaryHeap.len`

```grace
pub fn len(self) -> i64
```

Returns the number of elements in the heap.

### `BinaryHeap.clear`

```grace
pub fn clear(mut self)
```

Removes all elements while retaining allocated capacity.

