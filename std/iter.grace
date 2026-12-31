//! Grace Zero-Silent-Clone Lazy Iterator Pipelines (`std.iter`).
//!
//! `Iter[T]` is a unified lazy pull-based iterator producing values on demand
//! via `next(mut self) -> Option[T]` with zero intermediate container allocations.
//! Supports arbitrary chaining (`.filter`, `.map`, `.take_n`, `.skip`, `.enumerate`,
//! `.zip`, `.chain`, `.fold`, `.count`, `.any`, `.all`, `.find`, `.for_each`, `.collect`)
//! as well as direct `for x in it` loops.

use __mem
use std.prelude.{Option}

/// Core pull-based lazy iterator protocol.
pub trait Iterator[T] {
    fn next(mut self) -> Option[T]
}

struct __IterSlot[T] {
    item: T,
}

/// Zero-copy indexed pair yielded by `.enumerate()`.
pub struct EnumPair[T] {
    pub idx: i64,
    pub item: T,
}

/// Zero-copy pair yielded by `.zip(other)`.
pub struct ZipPair[A, B] {
    pub first: A,
    pub second: B,
}

struct __IterCursor {
    ptr: i64,
    idx: i64,
    end: i64,
    step: i64,
}

/// Lazy unified pull-based iterator over elements of type `T`.
/// Zero intermediate `Vec` allocations across arbitrarily deep pipelines.
pub struct Iter[T] {
    next_fn: fn() -> Option[T],
}

/// Lazy indexed iterator returned by `Iter[T].enumerate()`.
pub struct EnumIter[T] {
    inner: Iter[T],
    idx: i64,
}

/// Creates a zero-copy lazy `Iter[T]` borrowing `v`'s elements.
pub fn from_vec[T](v: Vec[T]) -> Iter[T] {
    let hdr = __mem.ptr_of(v)
    let cur = __IterCursor {
        ptr: __mem.load_i64(hdr, 0),
        idx: 0,
        end: __mem.load_i64(hdr, 8),
        step: 1,
    }
    Iter[T] {
        next_fn: move || {
            var c = cur
            if c.idx >= c.end { return Option[T].None }
            let slot = (c.ptr + c.idx * 8) as __IterSlot[T]
            c.idx += 1
            Option[T].Some(slot.item)
        },
    }
}

/// Creates a lazy `Iter[i64]` over `[start, end)`.
pub fn range(start: i64, end: i64) -> Iter[i64] {
    range_step(start, end, 1)
}

/// Creates a lazy `Iter[i64]` over `[start, end)` with step `step`.
pub fn range_step(start: i64, end: i64, step: i64) -> Iter[i64] {
    let cur = __IterCursor { ptr: 0, idx: start, end: end, step: step }
    Iter[i64] {
        next_fn: move || {
            var c = cur
            if c.step > 0 {
                if c.idx >= c.end { return Option[i64].None }
            } else if c.step < 0 {
                if c.idx <= c.end { return Option[i64].None }
            } else {
                return Option[i64].None
            }
            let v = c.idx
            c.idx += c.step
            Option[i64].Some(v)
        },
    }
}

/// Creates a zero-copy lazy byte iterator `Iter[i64]` over `s`.
pub fn bytes(s: str) -> Iter[i64] {
    let cur = __IterCursor {
        ptr: __mem.ptr_of(s),
        idx: 0,
        end: __rt.str_len(s),
        step: 1,
    }
    Iter[i64] {
        next_fn: move || {
            var c = cur
            if c.idx >= c.end { return Option[i64].None }
            let b = __mem.load_u8(c.ptr, c.idx)
            c.idx += 1
            Option[i64].Some(b)
        },
    }
}

impl[T] Iter[T] {
    /// Advances the iterator and returns the next value, or `Option.None`.
    pub fn next(mut self) -> Option[T] {
        (self.next_fn)()
    }

    /// Lazily transforms each item via `f` without allocating an intermediate container.
    pub fn map[U](take self, f: fn(T) -> U) -> Iter[U] {
        let src = self.next_fn
        Iter[U] {
            next_fn: move || {
                let item = src()
                match item {
                    .Some(v) => Option[U].Some(f(v)),
                    .None => Option[U].None,
                }
            },
        }
    }

    /// Lazily yields only items where `pred(item)` returns `true`.
    pub fn filter(take self, pred: fn(T) -> bool) -> Iter[T] {
        let src = self.next_fn
        Iter[T] {
            next_fn: move || {
                while true {
                    match src() {
                        .Some(v) => {
                            if pred(v) { return Option[T].Some(v) }
                        },
                        .None => return Option[T].None,
                    }
                }
                Option[T].None
            },
        }
    }

    /// Lazily yields at most `n` items.
    pub fn take_n(take self, n: i64) -> Iter[T] {
        let src = self.next_fn
        let st = __IterCursor { ptr: 0, idx: 0, end: n, step: 0 }
        Iter[T] {
            next_fn: move || {
                var c = st
                if c.idx >= c.end { return Option[T].None }
                c.idx += 1
                src()
            },
        }
    }

    /// Lazily skips the first `n` items.
    pub fn skip(take self, n: i64) -> Iter[T] {
        let src = self.next_fn
        let st = __IterCursor { ptr: 0, idx: 0, end: n, step: 0 }
        Iter[T] {
            next_fn: move || {
                var c = st
                while c.idx < c.end {
                    c.idx += 1
                    match src() {
                        .Some(_) => {},
                        .None => return Option[T].None,
                    }
                }
                src()
            },
        }
    }

    /// Lazily chains `other` after `self` is exhausted.
    pub fn chain(take self, take other: Iter[T]) -> Iter[T] {
        let a = self.next_fn
        let b = other.next_fn
        let st = __IterCursor { ptr: 0, idx: 0, end: 0, step: 0 }
        Iter[T] {
            next_fn: move || {
                var c = st
                if c.idx == 0 {
                    match a() {
                        .Some(v) => return Option[T].Some(v),
                        .None => { c.idx = 1 },
                    }
                }
                b()
            },
        }
    }

    /// Lazily pairs items from `self` and `other` in lock-step (`ZipPair[T, U]`).
    pub fn zip[U](take self, take other: Iter[U]) -> Iter[ZipPair[T, U]] {
        let a = self.next_fn
        let b = other.next_fn
        Iter[ZipPair[T, U]] {
            next_fn: move || {
                let ia = a()
                match ia {
                    .Some(av) => {
                        let ib = b()
                        match ib {
                            .Some(bv) => Option[ZipPair[T, U]].Some(ZipPair[T, U] { first: av, second: bv }),
                            .None => Option[ZipPair[T, U]].None,
                        }
                    },
                    .None => Option[ZipPair[T, U]].None,
                }
            },
        }
    }

    /// Pairs each item with its 0-based index (`EnumPair[T]`).
    pub fn enumerate(take self) -> EnumIter[T] {
        EnumIter[T] { inner: take self, idx: 0 }
    }

    /// Folds all remaining items into an accumulator starting from `init`.
    pub fn fold[A](mut self, take init: A, f: fn(A, T) -> A) -> A {
        var acc = take init
        while true {
            match self.next() {
                .Some(v) => { acc = f(take acc, v) },
                .None => break,
            }
        }
        acc
    }

    /// Consumes the iterator and returns the total item count.
    pub fn count(mut self) -> i64 {
        var n: i64 = 0
        while true {
            match self.next() {
                .Some(_) => { n += 1 },
                .None => break,
            }
        }
        n
    }

    /// Returns `true` if any item satisfies `pred` (short-circuiting).
    pub fn any(mut self, pred: fn(T) -> bool) -> bool {
        while true {
            match self.next() {
                .Some(v) => { if pred(v) { return true } },
                .None => break,
            }
        }
        false
    }

    /// Returns `true` if all items satisfy `pred` (short-circuiting).
    pub fn all(mut self, pred: fn(T) -> bool) -> bool {
        while true {
            match self.next() {
                .Some(v) => { if !pred(v) { return false } },
                .None => break,
            }
        }
        true
    }

    /// Returns the first item matching `pred`, or `Option.None`.
    pub fn find(mut self, pred: fn(T) -> bool) -> Option[T] {
        while true {
            match self.next() {
                .Some(v) => { if pred(v) { return Option[T].Some(v) } },
                .None => break,
            }
        }
        Option[T].None
    }

    /// Applies `f` to every remaining item.
    pub fn for_each(mut self, f: fn(T)) {
        while true {
            match self.next() {
                .Some(v) => { f(v) },
                .None => break,
            }
        }
    }

    /// Collects all remaining items into an owned `Vec[T]`.
    pub fn collect(mut self) -> Vec[T] {
        var out = Vec[T].new()
        while true {
            match self.next() {
                .Some(v) => { out.push(v) },
                .None => break,
            }
        }
        out
    }
}

impl[T] EnumIter[T] {
    pub fn next(mut self) -> Option[EnumPair[T]] {
        match self.inner.next() {
            .Some(v) => {
                let i = self.idx
                self.idx += 1
                Option[EnumPair[T]].Some(EnumPair[T] { idx: i, item: v })
            },
            .None => Option[EnumPair[T]].None,
        }
    }

    pub fn fold[A](mut self, take init: A, f: fn(A, EnumPair[T]) -> A) -> A {
        var acc = take init
        while true {
            match self.next() {
                .Some(v) => { acc = f(take acc, v) },
                .None => break,
            }
        }
        acc
    }

    pub fn count(mut self) -> i64 {
        var n: i64 = 0
        while true {
            match self.next() {
                .Some(_) => { n += 1 },
                .None => break,
            }
        }
        n
    }

    pub fn collect(mut self) -> Vec[EnumPair[T]] {
        var out = Vec[EnumPair[T]].new()
        while true {
            match self.next() {
                .Some(v) => { out.push(v) },
                .None => break,
            }
        }
        out
    }
}
