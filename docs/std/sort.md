# `sort`

```grace
use sort
```

Grace Sorting & Binary Search (`std.sort`).

Backed by a branchless Pattern-Defeating Quicksort (`pdqsort`):
- O(n log n) worst-case guaranteed via heapsort fallback on bad pivots
- O(n) on already-sorted, reverse-sorted, and all-equal inputs
- Block-partitioning (BlockQuicksort) eliminating branch mispredictions
- Insertion sort cutoff for small partitions (`<= 24`) & Tukey Ninther pivots

## Functions

### `asc`

```grace
pub fn asc(mut v: Vec[i64])
```

Sorts `v` in ascending order using branchless `pdqsort`.

### `desc`

```grace
pub fn desc(mut v: Vec[i64])
```

Sorts `v` in descending order using branchless `pdqsort`.

### `is_sorted`

```grace
pub fn is_sorted(v: Vec[i64]) -> bool
```

Returns `true` if `v` is sorted in non-decreasing order.

### `binary_search`

```grace
pub fn binary_search(v: Vec[i64], target: i64) -> i64
```

Binary searches sorted `v` for `target`; returns index or `-1` if absent.

### `lower_bound`

```grace
pub fn lower_bound(v: Vec[i64], target: i64) -> i64
```

First index `i` where `v[i] >= target` (or `v.len()` if all elements `< target`).

### `upper_bound`

```grace
pub fn upper_bound(v: Vec[i64], target: i64) -> i64
```

First index `i` where `v[i] > target` (or `v.len()` if all elements `<= target`).

### `nth_element`

```grace
pub fn nth_element(mut v: Vec[i64], k: i64) -> i64
```

Partitions `v` in O(n) expected time so `v[k]` holds the `k`-th smallest element.

