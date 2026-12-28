//! Grace Standard Library Prelude (`std.prelude`).
//!
//! Automatically available in every Grace module: `Option`, `Result`, `Ordering`,
//! core algebraic traits (`Eq`, `Ord`, `Hash`, `Display`, `Clone`, `Default`, `Close`),
//! and panic-free value helpers.

pub enum Option[T] {
    None,
    Some(T),
}

pub enum Result[T, E] {
    Ok(T),
    Err(E),
}

pub copy enum Ordering {
    Less,
    Equal,
    Greater,
}

pub trait Eq {
    fn eq(self, other: Self) -> bool
}

pub trait Ord: Eq {
    fn cmp(self, other: Self) -> Ordering
}

pub trait Hash {
    fn hash_u64(self) -> u64
}

pub trait Display {
    fn fmt(self) -> str
}

pub trait Clone {
    fn clone(self) -> Self
}

pub trait Default {
    fn default() -> Self
}

pub trait Close {
    type Error
    fn close(take self)
}

pub fn identity_i64(x: i64) -> i64 {
    x
}
