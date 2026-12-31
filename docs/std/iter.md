# `std.iter`

```grace
use std.iter
```

Grace Zero-Silent-Clone Lazy Iterator Pipelines (`std.iter`).

`Iter[T]` is a unified lazy pull-based iterator producing values on demand
via `next(mut self) -> Option[T]` with zero intermediate container allocations.
Supports arbitrary chaining (`.filter`, `.map`, `.take_n`, `.skip`, `.enumerate`,
`.zip`, `.chain`, `.fold`, `.count`, `.any`, `.all`, `.find`, `.for_each`, `.collect`)
as well as direct `for x in it` loops.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/iter.grace)

## Traits

### `Iterator` · [L13](https://github.com/egoist/grace/blob/master/std/iter.grace#L13)

```grace
pub trait Iterator[T] {
    fn next(mut self) -> Option[T]
}
```

Core pull-based lazy iterator protocol.

## Types & Structs

### `EnumPair` · [L22](https://github.com/egoist/grace/blob/master/std/iter.grace#L22)

```grace
pub struct EnumPair[T] {
    pub idx: i64,
    pub item: T,
}
```

Zero-copy indexed pair yielded by `.enumerate()`.

### `ZipPair` · [L28](https://github.com/egoist/grace/blob/master/std/iter.grace#L28)

```grace
pub struct ZipPair[A, B] {
    pub first: A,
    pub second: B,
}
```

Zero-copy pair yielded by `.zip(other)`.

### `Iter` · [L42](https://github.com/egoist/grace/blob/master/std/iter.grace#L42)

```grace
pub struct Iter[T] {
    next_fn: fn() -> Option[T],
}
```

Lazy unified pull-based iterator over elements of type `T`.
Zero intermediate `Vec` allocations across arbitrarily deep pipelines.

### `EnumIter` · [L47](https://github.com/egoist/grace/blob/master/std/iter.grace#L47)

```grace
pub struct EnumIter[T] {
    inner: Iter[T],
    idx: i64,
}
```

Lazy indexed iterator returned by `Iter[T].enumerate()`.

## Functions

### `from_vec` · [L53](https://github.com/egoist/grace/blob/master/std/iter.grace#L53)

```grace
pub fn from_vec[T](v: Vec[T]) -> Iter[T]
```

Creates a zero-copy lazy `Iter[T]` borrowing `v`'s elements.

### `range` · [L73](https://github.com/egoist/grace/blob/master/std/iter.grace#L73)

```grace
pub fn range(start: i64, end: i64) -> Iter[i64]
```

Creates a lazy `Iter[i64]` over `[start, end)`.

### `range_step` · [L78](https://github.com/egoist/grace/blob/master/std/iter.grace#L78)

```grace
pub fn range_step(start: i64, end: i64, step: i64) -> Iter[i64]
```

Creates a lazy `Iter[i64]` over `[start, end)` with step `step`.

### `bytes` · [L98](https://github.com/egoist/grace/blob/master/std/iter.grace#L98)

```grace
pub fn bytes(s: str) -> Iter[i64]
```

Creates a zero-copy lazy byte iterator `Iter[i64]` over `s`.

## Methods

### `Iter.next` · [L118](https://github.com/egoist/grace/blob/master/std/iter.grace#L118)

```grace
pub fn next(mut self) -> Option[T]
```

Advances the iterator and returns the next value, or `Option.None`.

### `Iter.map` · [L123](https://github.com/egoist/grace/blob/master/std/iter.grace#L123)

```grace
pub fn map[U](take self, f: fn(T) -> U) -> Iter[U]
```

Lazily transforms each item via `f` without allocating an intermediate container.

### `Iter.filter` · [L137](https://github.com/egoist/grace/blob/master/std/iter.grace#L137)

```grace
pub fn filter(take self, pred: fn(T) -> bool) -> Iter[T]
```

Lazily yields only items where `pred(item)` returns `true`.

### `Iter.take_n` · [L155](https://github.com/egoist/grace/blob/master/std/iter.grace#L155)

```grace
pub fn take_n(take self, n: i64) -> Iter[T]
```

Lazily yields at most `n` items.

### `Iter.skip` · [L169](https://github.com/egoist/grace/blob/master/std/iter.grace#L169)

```grace
pub fn skip(take self, n: i64) -> Iter[T]
```

Lazily skips the first `n` items.

### `Iter.chain` · [L188](https://github.com/egoist/grace/blob/master/std/iter.grace#L188)

```grace
pub fn chain(take self, take other: Iter[T]) -> Iter[T]
```

Lazily chains `other` after `self` is exhausted.

### `Iter.zip` · [L207](https://github.com/egoist/grace/blob/master/std/iter.grace#L207)

```grace
pub fn zip[U](take self, take other: Iter[U]) -> Iter[ZipPair[T, U]]
```

Lazily pairs items from `self` and `other` in lock-step (`ZipPair[T, U]`).

### `Iter.enumerate` · [L228](https://github.com/egoist/grace/blob/master/std/iter.grace#L228)

```grace
pub fn enumerate(take self) -> EnumIter[T]
```

Pairs each item with its 0-based index (`EnumPair[T]`).

### `Iter.fold` · [L233](https://github.com/egoist/grace/blob/master/std/iter.grace#L233)

```grace
pub fn fold[A](mut self, take init: A, f: fn(A, T) -> A) -> A
```

Folds all remaining items into an accumulator starting from `init`.

### `Iter.count` · [L245](https://github.com/egoist/grace/blob/master/std/iter.grace#L245)

```grace
pub fn count(mut self) -> i64
```

Consumes the iterator and returns the total item count.

### `Iter.any` · [L257](https://github.com/egoist/grace/blob/master/std/iter.grace#L257)

```grace
pub fn any(mut self, pred: fn(T) -> bool) -> bool
```

Returns `true` if any item satisfies `pred` (short-circuiting).

### `Iter.all` · [L268](https://github.com/egoist/grace/blob/master/std/iter.grace#L268)

```grace
pub fn all(mut self, pred: fn(T) -> bool) -> bool
```

Returns `true` if all items satisfy `pred` (short-circuiting).

### `Iter.find` · [L279](https://github.com/egoist/grace/blob/master/std/iter.grace#L279)

```grace
pub fn find(mut self, pred: fn(T) -> bool) -> Option[T]
```

Returns the first item matching `pred`, or `Option.None`.

### `Iter.for_each` · [L290](https://github.com/egoist/grace/blob/master/std/iter.grace#L290)

```grace
pub fn for_each(mut self, f: fn(T))
```

Applies `f` to every remaining item.

### `Iter.collect` · [L300](https://github.com/egoist/grace/blob/master/std/iter.grace#L300)

```grace
pub fn collect(mut self) -> Vec[T]
```

Collects all remaining items into an owned `Vec[T]`.

### `EnumIter.next` · [L313](https://github.com/egoist/grace/blob/master/std/iter.grace#L313)

```grace
pub fn next(mut self) -> Option[EnumPair[T]]
```

### `EnumIter.fold` · [L324](https://github.com/egoist/grace/blob/master/std/iter.grace#L324)

```grace
pub fn fold[A](mut self, take init: A, f: fn(A, EnumPair[T]) -> A) -> A
```

### `EnumIter.count` · [L335](https://github.com/egoist/grace/blob/master/std/iter.grace#L335)

```grace
pub fn count(mut self) -> i64
```

### `EnumIter.collect` · [L346](https://github.com/egoist/grace/blob/master/std/iter.grace#L346)

```grace
pub fn collect(mut self) -> Vec[EnumPair[T]]
```

