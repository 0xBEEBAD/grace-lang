# `std.sort`

```grace
use std.sort
```

Grace 100% Pure-Grace Sorting, Selection & Binary Search (`std.sort`).

Zero C runtime (`__rt.sort_*`) dependencies:
- `asc` / `desc`: Hybrid 8-bit/11-bit LSD Radix Sort (`n >= 2048`, O(N) linear time
  with constant-slice skipping & sorted/reversed fast paths) + Pattern-Defeating
  Quicksort (`pdqsort`) with median-of-3 / Tukey ninther pivots, insertion sort
  cutoff (`<= 24`), partial insertion sort, equal-element partitioning, and heapsort
  worst-case O(N log N) guarantee.
- `nth_element`: O(N) expected Quickselect with median-of-3 / ninther & heapsort guard.
- `sort_f64_asc` / `sort_f64_desc`: Exact IEEE-754 totalOrder sort
  (`-NaN < -Inf < -finite < -0.0 < +0.0 < +finite < +Inf < +NaN`), O(N) radix for large `n`.
- `sort_str_asc` / `sort_str_desc`: Zero-allocation 3-way PDQSort over contiguous byte arena
  with 8-byte SWAR big-endian comparisons.
- `sort_by`: Generic comparator PDQSort with heapsort fallback.
- `is_sorted`, `binary_search`, `lower_bound`, `upper_bound`.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/sort.grace)

## Functions

### `asc` · [L1466](https://github.com/egoist/grace/blob/master/std/sort.grace#L1466)

```grace
pub fn asc(mut v: Vec[i64])
```

Sorts `v` in ascending order using In-Place 8-bit MSB Radix Sort (`n >= 2048`) + PDQSort.

### `desc` · [L1477](https://github.com/egoist/grace/blob/master/std/sort.grace#L1477)

```grace
pub fn desc(mut v: Vec[i64])
```

Sorts `v` in descending order using In-Place 8-bit MSB Radix Sort (`n >= 2048`) + PDQSort.

### `nth_element` · [L1494](https://github.com/egoist/grace/blob/master/std/sort.grace#L1494)

```grace
pub fn nth_element(mut v: Vec[i64], k: i64) -> i64
```

Partitions `v` in O(N) expected (O(N log N) worst-case) so that `v[k]` holds the
`k`-th smallest element (0-indexed), with `v[0..k] <= v[k] <= v[k+1..n]`.
Returns `v[k]`, or `0` if `k` is out of range.

### `sort_f64_asc` · [L1833](https://github.com/egoist/grace/blob/master/std/sort.grace#L1833)

```grace
pub fn sort_f64_asc(mut v: Vec[f64])
```

Sorts `Vec[f64]` in ascending IEEE-754 totalOrder
(`-NaN < -Inf < negative < -0.0 < +0.0 < positive < +Inf < +NaN`).

### `sort_f64_desc` · [L1839](https://github.com/egoist/grace/blob/master/std/sort.grace#L1839)

```grace
pub fn sort_f64_desc(mut v: Vec[f64])
```

Sorts `Vec[f64]` in descending IEEE-754 totalOrder
(`+NaN > +Inf > positive > +0.0 > -0.0 > negative > -Inf > -NaN`).

### `sort_str_asc` · [L2061](https://github.com/egoist/grace/blob/master/std/sort.grace#L2061)

```grace
pub fn sort_str_asc(mut v: StrVec)
```

Sorts `StrVec` in ascending lexicographical UTF-8 byte order via 3-way PDQSort.

### `sort_str_desc` · [L2066](https://github.com/egoist/grace/blob/master/std/sort.grace#L2066)

```grace
pub fn sort_str_desc(mut v: StrVec)
```

Sorts `StrVec` in descending lexicographical UTF-8 byte order via 3-way PDQSort.

### `sort_by` · [L2280](https://github.com/egoist/grace/blob/master/std/sort.grace#L2280)

```grace
pub fn sort_by(mut v: Vec[i64], cmp: fn(i64, i64) -> i64)
```

Sorts `v` in place using comparator `cmp(a, b)` (`< 0` if `a < b`, `0` if equal, `> 0` if `a > b`)
via Pattern-Defeating Quicksort with heapsort O(N log N) fallback.

### `is_sorted` · [L2291](https://github.com/egoist/grace/blob/master/std/sort.grace#L2291)

```grace
pub fn is_sorted(v: Vec[i64]) -> bool
```

Returns `true` iff `v` is sorted in non-decreasing order.

### `binary_search` · [L2304](https://github.com/egoist/grace/blob/master/std/sort.grace#L2304)

```grace
pub fn binary_search(v: Vec[i64], target: i64) -> i64
```

Binary searches sorted `v` for `target`; returns matching index or `-1` if absent.

### `lower_bound` · [L2322](https://github.com/egoist/grace/blob/master/std/sort.grace#L2322)

```grace
pub fn lower_bound(v: Vec[i64], target: i64) -> i64
```

Returns first index `i` where `v[i] >= target` (or `v.len()` if all elements `< target`).

### `upper_bound` · [L2337](https://github.com/egoist/grace/blob/master/std/sort.grace#L2337)

```grace
pub fn upper_bound(v: Vec[i64], target: i64) -> i64
```

Returns first index `i` where `v[i] > target` (or `v.len()` if all elements `<= target`).

