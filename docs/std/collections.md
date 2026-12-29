# `std.collections`

```grace
use std.collections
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

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/collections.grace)

## Types & Structs

### `HashMap` · [L14](https://github.com/egoist/grace/blob/master/std/collections.grace#L14)

```grace
pub struct HashMap
```

16-way SSE2 SwissTable open-addressing map from `i64` to `i64` using WyHash (RAII-freed).

### `SecureMap` · [L40](https://github.com/egoist/grace/blob/master/std/collections.grace#L40)

```grace
pub struct SecureMap
```

DoS-resistant 16-way SSE2 SwissTable map (`i64 -> i64`) using keyed SipHash-1-3 (RAII-freed).

### `HashSet` · [L66](https://github.com/egoist/grace/blob/master/std/collections.grace#L66)

```grace
pub struct HashSet
```

16-way SSE2 SwissTable set of `i64` keys (RAII-freed).

### `StrMap` · [L86](https://github.com/egoist/grace/blob/master/std/collections.grace#L86)

```grace
pub struct StrMap
```

String-keyed 16-way SSE2 SwissTable map (`str -> i64`, RAII-freed).

### `Dict` · [L108](https://github.com/egoist/grace/blob/master/std/collections.grace#L108)

```grace
pub struct Dict
```

String-to-string 16-way SSE2 SwissTable dictionary (`str -> str`, RAII-freed).

### `Deque` · [L136](https://github.com/egoist/grace/blob/master/std/collections.grace#L136)

```grace
pub struct Deque
```

Power-of-2 ring-buffer double-ended queue of `i64` values with O(1) push/pop at both ends (RAII-freed).

### `BinaryHeap` · [L162](https://github.com/egoist/grace/blob/master/std/collections.grace#L162)

```grace
pub struct BinaryHeap
```

Cache-friendly 4-ary max-heap priority queue of `i64` values (RAII-freed).

## Functions

### `sum_i64` · [L182](https://github.com/egoist/grace/blob/master/std/collections.grace#L182)

```grace
pub fn sum_i64(v: Vec[i64]) -> i64
```

Sums all `i64` elements in `v` (DBM proves loop bounds for AVX2 vectorization).

### `min_i64` · [L191](https://github.com/egoist/grace/blob/master/std/collections.grace#L191)

```grace
pub fn min_i64(v: Vec[i64], default_val: i64) -> i64
```

Returns the minimum value in non-empty `v`, or `default_val` if empty.

### `max_i64` · [L206](https://github.com/egoist/grace/blob/master/std/collections.grace#L206)

```grace
pub fn max_i64(v: Vec[i64], default_val: i64) -> i64
```

Returns the maximum value in non-empty `v`, or `default_val` if empty.

### `reverse` · [L221](https://github.com/egoist/grace/blob/master/std/collections.grace#L221)

```grace
pub fn reverse(mut v: Vec[i64])
```

Reverses `v` in place in O(n) time and O(1) memory.

## Methods

### `HashMap.new` · [L18](https://github.com/egoist/grace/blob/master/std/collections.grace#L18)

```grace
pub fn new() -> HashMap
```

Creates an empty `HashMap`.

### `HashMap.with_capacity` · [L20](https://github.com/egoist/grace/blob/master/std/collections.grace#L20)

```grace
pub fn with_capacity(cap: i64) -> HashMap
```

Creates an empty `HashMap` pre-sized for `cap` entries.

### `HashMap.insert` · [L22](https://github.com/egoist/grace/blob/master/std/collections.grace#L22)

```grace
pub fn insert(mut self, key: i64, val: i64)
```

Inserts or overwrites `key -> val`.

### `HashMap.get_or` · [L24](https://github.com/egoist/grace/blob/master/std/collections.grace#L24)

```grace
pub fn get_or(self, key: i64, default_val: i64) -> i64
```

Returns the value for `key`, or `default_val` if absent.

### `HashMap.contains` · [L26](https://github.com/egoist/grace/blob/master/std/collections.grace#L26)

```grace
pub fn contains(self, key: i64) -> bool
```

Returns `true` if `key` is present.

### `HashMap.remove` · [L28](https://github.com/egoist/grace/blob/master/std/collections.grace#L28)

```grace
pub fn remove(mut self, key: i64) -> bool
```

Removes `key`; returns `true` if it was present.

### `HashMap.len` · [L30](https://github.com/egoist/grace/blob/master/std/collections.grace#L30)

```grace
pub fn len(self) -> i64
```

Returns the number of entries in the map.

### `HashMap.is_empty` · [L32](https://github.com/egoist/grace/blob/master/std/collections.grace#L32)

```grace
pub fn is_empty(self) -> bool
```

Returns `true` if the map has zero entries.

### `HashMap.clear` · [L34](https://github.com/egoist/grace/blob/master/std/collections.grace#L34)

```grace
pub fn clear(mut self)
```

Removes all entries while retaining allocated capacity.

### `HashMap.sum_values` · [L36](https://github.com/egoist/grace/blob/master/std/collections.grace#L36)

```grace
pub fn sum_values(self) -> i64
```

Returns the sum of all stored values.

### `SecureMap.new` · [L44](https://github.com/egoist/grace/blob/master/std/collections.grace#L44)

```grace
pub fn new() -> SecureMap
```

Creates an empty `SecureMap` with a fresh random SipHash key.

### `SecureMap.with_capacity` · [L46](https://github.com/egoist/grace/blob/master/std/collections.grace#L46)

```grace
pub fn with_capacity(cap: i64) -> SecureMap
```

Creates an empty `SecureMap` pre-sized for `cap` entries.

### `SecureMap.insert` · [L48](https://github.com/egoist/grace/blob/master/std/collections.grace#L48)

```grace
pub fn insert(mut self, key: i64, val: i64)
```

Inserts or overwrites `key -> val`.

### `SecureMap.get_or` · [L50](https://github.com/egoist/grace/blob/master/std/collections.grace#L50)

```grace
pub fn get_or(self, key: i64, default_val: i64) -> i64
```

Returns the value for `key`, or `default_val` if absent.

### `SecureMap.contains` · [L52](https://github.com/egoist/grace/blob/master/std/collections.grace#L52)

```grace
pub fn contains(self, key: i64) -> bool
```

Returns `true` if `key` is present.

### `SecureMap.remove` · [L54](https://github.com/egoist/grace/blob/master/std/collections.grace#L54)

```grace
pub fn remove(mut self, key: i64) -> bool
```

Removes `key`; returns `true` if it was present.

### `SecureMap.len` · [L56](https://github.com/egoist/grace/blob/master/std/collections.grace#L56)

```grace
pub fn len(self) -> i64
```

Returns the number of entries in the map.

### `SecureMap.is_empty` · [L58](https://github.com/egoist/grace/blob/master/std/collections.grace#L58)

```grace
pub fn is_empty(self) -> bool
```

Returns `true` if the map has zero entries.

### `SecureMap.clear` · [L60](https://github.com/egoist/grace/blob/master/std/collections.grace#L60)

```grace
pub fn clear(mut self)
```

Removes all entries while retaining allocated capacity.

### `SecureMap.sum_values` · [L62](https://github.com/egoist/grace/blob/master/std/collections.grace#L62)

```grace
pub fn sum_values(self) -> i64
```

Returns the sum of all stored values.

### `HashSet.new` · [L70](https://github.com/egoist/grace/blob/master/std/collections.grace#L70)

```grace
pub fn new() -> HashSet
```

Creates an empty `HashSet`.

### `HashSet.with_capacity` · [L72](https://github.com/egoist/grace/blob/master/std/collections.grace#L72)

```grace
pub fn with_capacity(cap: i64) -> HashSet
```

Creates an empty `HashSet` pre-sized for `cap` elements.

### `HashSet.insert` · [L74](https://github.com/egoist/grace/blob/master/std/collections.grace#L74)

```grace
pub fn insert(mut self, key: i64) -> bool
```

Inserts `key`; returns `true` if `key` was newly added.

### `HashSet.contains` · [L76](https://github.com/egoist/grace/blob/master/std/collections.grace#L76)

```grace
pub fn contains(self, key: i64) -> bool
```

Returns `true` if `key` is in the set.

### `HashSet.remove` · [L78](https://github.com/egoist/grace/blob/master/std/collections.grace#L78)

```grace
pub fn remove(mut self, key: i64) -> bool
```

Removes `key`; returns `true` if it was present.

### `HashSet.len` · [L80](https://github.com/egoist/grace/blob/master/std/collections.grace#L80)

```grace
pub fn len(self) -> i64
```

Returns the number of elements in the set.

### `HashSet.clear` · [L82](https://github.com/egoist/grace/blob/master/std/collections.grace#L82)

```grace
pub fn clear(mut self)
```

Removes all elements while retaining allocated capacity.

### `StrMap.new` · [L90](https://github.com/egoist/grace/blob/master/std/collections.grace#L90)

```grace
pub fn new() -> StrMap
```

Creates an empty `StrMap`.

### `StrMap.with_capacity` · [L92](https://github.com/egoist/grace/blob/master/std/collections.grace#L92)

```grace
pub fn with_capacity(cap: i64) -> StrMap
```

Creates an empty `StrMap` pre-sized for `cap` entries.

### `StrMap.insert` · [L94](https://github.com/egoist/grace/blob/master/std/collections.grace#L94)

```grace
pub fn insert(mut self, key: str, val: i64)
```

Inserts or overwrites `key -> val`.

### `StrMap.get_or` · [L96](https://github.com/egoist/grace/blob/master/std/collections.grace#L96)

```grace
pub fn get_or(self, key: str, default_val: i64) -> i64
```

Returns the value for `key`, or `default_val` if absent.

### `StrMap.contains` · [L98](https://github.com/egoist/grace/blob/master/std/collections.grace#L98)

```grace
pub fn contains(self, key: str) -> bool
```

Returns `true` if `key` is present.

### `StrMap.remove` · [L100](https://github.com/egoist/grace/blob/master/std/collections.grace#L100)

```grace
pub fn remove(mut self, key: str) -> bool
```

Removes `key`; returns `true` if it was present.

### `StrMap.len` · [L102](https://github.com/egoist/grace/blob/master/std/collections.grace#L102)

```grace
pub fn len(self) -> i64
```

Returns the number of entries in the map.

### `StrMap.clear` · [L104](https://github.com/egoist/grace/blob/master/std/collections.grace#L104)

```grace
pub fn clear(mut self)
```

Removes all entries while retaining allocated capacity.

### `Dict.new` · [L112](https://github.com/egoist/grace/blob/master/std/collections.grace#L112)

```grace
pub fn new() -> Dict
```

Creates an empty `Dict`.

### `Dict.with_capacity` · [L114](https://github.com/egoist/grace/blob/master/std/collections.grace#L114)

```grace
pub fn with_capacity(cap: i64) -> Dict
```

Creates an empty `Dict` pre-sized for `cap` entries.

### `Dict.set` · [L116](https://github.com/egoist/grace/blob/master/std/collections.grace#L116)

```grace
pub fn set(mut self, key: str, val: str)
```

Inserts or overwrites `key -> val`.

### `Dict.get` · [L118](https://github.com/egoist/grace/blob/master/std/collections.grace#L118)

```grace
pub fn get(self, key: str) -> str
```

Returns the value for `key`, or `""` if absent.

### `Dict.get_or` · [L120](https://github.com/egoist/grace/blob/master/std/collections.grace#L120)

```grace
pub fn get_or(self, key: str, default_val: str) -> str
```

Returns the value for `key`, or `default_val` if absent.

### `Dict.contains` · [L122](https://github.com/egoist/grace/blob/master/std/collections.grace#L122)

```grace
pub fn contains(self, key: str) -> bool
```

Returns `true` if `key` is present.

### `Dict.remove` · [L124](https://github.com/egoist/grace/blob/master/std/collections.grace#L124)

```grace
pub fn remove(mut self, key: str) -> bool
```

Removes `key`; returns `true` if it was present.

### `Dict.len` · [L126](https://github.com/egoist/grace/blob/master/std/collections.grace#L126)

```grace
pub fn len(self) -> i64
```

Returns the number of entries in the dictionary.

### `Dict.is_empty` · [L128](https://github.com/egoist/grace/blob/master/std/collections.grace#L128)

```grace
pub fn is_empty(self) -> bool
```

Returns `true` if the dictionary has zero entries.

### `Dict.keys` · [L130](https://github.com/egoist/grace/blob/master/std/collections.grace#L130)

```grace
pub fn keys(self) -> StrVec
```

Returns all keys currently in the dictionary as a `StrVec`.

### `Dict.clear` · [L132](https://github.com/egoist/grace/blob/master/std/collections.grace#L132)

```grace
pub fn clear(mut self)
```

Removes all entries while retaining allocated capacity.

### `Deque.new` · [L140](https://github.com/egoist/grace/blob/master/std/collections.grace#L140)

```grace
pub fn new() -> Deque
```

Creates an empty `Deque`.

### `Deque.with_capacity` · [L142](https://github.com/egoist/grace/blob/master/std/collections.grace#L142)

```grace
pub fn with_capacity(cap: i64) -> Deque
```

Creates an empty `Deque` pre-allocated for `cap` elements.

### `Deque.push_back` · [L144](https://github.com/egoist/grace/blob/master/std/collections.grace#L144)

```grace
pub fn push_back(mut self, val: i64)
```

Appends `val` to the back of the deque.

### `Deque.push_front` · [L146](https://github.com/egoist/grace/blob/master/std/collections.grace#L146)

```grace
pub fn push_front(mut self, val: i64)
```

Prepends `val` to the front of the deque.

### `Deque.pop_back` · [L148](https://github.com/egoist/grace/blob/master/std/collections.grace#L148)

```grace
pub fn pop_back(mut self) -> i64
```

Removes and returns the back element.

### `Deque.pop_front` · [L150](https://github.com/egoist/grace/blob/master/std/collections.grace#L150)

```grace
pub fn pop_front(mut self) -> i64
```

Removes and returns the front element.

### `Deque.peek_front` · [L152](https://github.com/egoist/grace/blob/master/std/collections.grace#L152)

```grace
pub fn peek_front(self) -> i64
```

Returns the front element without removing it.

### `Deque.peek_back` · [L154](https://github.com/egoist/grace/blob/master/std/collections.grace#L154)

```grace
pub fn peek_back(self) -> i64
```

Returns the back element without removing it.

### `Deque.len` · [L156](https://github.com/egoist/grace/blob/master/std/collections.grace#L156)

```grace
pub fn len(self) -> i64
```

Returns the number of elements in the deque.

### `Deque.clear` · [L158](https://github.com/egoist/grace/blob/master/std/collections.grace#L158)

```grace
pub fn clear(mut self)
```

Removes all elements while retaining allocated capacity.

### `BinaryHeap.new` · [L166](https://github.com/egoist/grace/blob/master/std/collections.grace#L166)

```grace
pub fn new() -> BinaryHeap
```

Creates an empty `BinaryHeap`.

### `BinaryHeap.with_capacity` · [L168](https://github.com/egoist/grace/blob/master/std/collections.grace#L168)

```grace
pub fn with_capacity(cap: i64) -> BinaryHeap
```

Creates an empty `BinaryHeap` pre-allocated for `cap` elements.

### `BinaryHeap.push` · [L170](https://github.com/egoist/grace/blob/master/std/collections.grace#L170)

```grace
pub fn push(mut self, val: i64)
```

Pushes `val` onto the heap.

### `BinaryHeap.pop` · [L172](https://github.com/egoist/grace/blob/master/std/collections.grace#L172)

```grace
pub fn pop(mut self) -> i64
```

Removes and returns the maximum element.

### `BinaryHeap.peek` · [L174](https://github.com/egoist/grace/blob/master/std/collections.grace#L174)

```grace
pub fn peek(self) -> i64
```

Returns the maximum element without removing it.

### `BinaryHeap.len` · [L176](https://github.com/egoist/grace/blob/master/std/collections.grace#L176)

```grace
pub fn len(self) -> i64
```

Returns the number of elements in the heap.

### `BinaryHeap.clear` · [L178](https://github.com/egoist/grace/blob/master/std/collections.grace#L178)

```grace
pub fn clear(mut self)
```

Removes all elements while retaining allocated capacity.

