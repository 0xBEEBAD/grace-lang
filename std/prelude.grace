//! Grace Standard Library Prelude (`std.prelude`).
//!
//! Automatically available in every Grace module: `Option`, `Result`, `Ordering`,
//! core algebraic traits (`Eq`, `Ord`, `Hash`, `Display`, `Clone`, `Default`, `Close`),
//! and panic-free value helpers.

/// Represents an optional value: either `Some(T)` or `None` (niche-optimized to a single pointer word).
pub enum Option[T] {
    None,
    Some(T),
}

/// Represents either success (`Ok(T)`) or failure (`Err(E)`).
pub enum Result[T, E] {
    Ok(T),
    Err(E),
}

/// Result of a total ordering comparison between two values.
pub copy enum Ordering {
    Less,
    Equal,
    Greater,
}

/// Structural value equality (`==` and `!=`).
pub trait Eq {
    fn eq(self, other: Self) -> bool
}

/// Total ordering comparison (`<`, `<=`, `>`, `>=`).
pub trait Ord: Eq {
    fn cmp(self, other: Self) -> Ordering
}

/// Deterministic 64-bit hashing for use as `HashMap` / `HashSet` keys.
pub trait Hash {
    fn hash_u64(self) -> u64
}

/// User-facing string formatting for interpolation and printing.
pub trait Display {
    fn fmt(self) -> str
}

/// Explicit value duplication (Grace never inserts hidden clones).
pub trait Clone {
    fn clone(self) -> Self
}

/// Default zero/empty value constructor for a type.
pub trait Default {
    fn default() -> Self
}

/// Linear resource finalizer consumed by value (`take self`).
pub trait Close {
    type Error
    fn close(take self)
}

/// Returns `x` unchanged (identity combinator for `i64`).
pub fn identity_i64(x: i64) -> i64 {
    x
}
