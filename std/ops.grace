//! Grace Standard Algebraic Operator Overloading Traits (`std.ops`).
//!
//! Implementing any of these traits on a user struct enables the corresponding
//! built-in operator syntax (`+`, `-`, `*`, `/`, `%`, unary `-`, `&`, `|`, `^`,
//! `<<`, `>>`, `x[i]`) with zero overhead on primitives (direct monomorphized calls).

/// Addition operator (`lhs + rhs` and `lhs += rhs`).
pub trait Add {
    fn add(self, rhs: Self) -> Self
}

/// Subtraction operator (`lhs - rhs` and `lhs -= rhs`).
pub trait Sub {
    fn sub(self, rhs: Self) -> Self
}

/// Multiplication operator (`lhs * rhs` and `lhs *= rhs`).
pub trait Mul {
    fn mul(self, rhs: Self) -> Self
}

/// Division operator (`lhs / rhs` and `lhs /= rhs`).
pub trait Div {
    fn div(self, rhs: Self) -> Self
}

/// Remainder operator (`lhs % rhs` and `lhs %= rhs`).
pub trait Rem {
    fn rem(self, rhs: Self) -> Self
}

/// Unary negation operator (`-x`).
pub trait Neg {
    fn neg(self) -> Self
}

/// Bitwise AND operator (`lhs & rhs` and `lhs &= rhs`).
pub trait BitAnd {
    fn bitand(self, rhs: Self) -> Self
}

/// Bitwise OR operator (`lhs | rhs` and `lhs |= rhs`).
pub trait BitOr {
    fn bitor(self, rhs: Self) -> Self
}

/// Bitwise XOR operator (`lhs ^ rhs` and `lhs ^= rhs`).
pub trait BitXor {
    fn bitxor(self, rhs: Self) -> Self
}

/// Left shift operator (`lhs << rhs` and `lhs <<= rhs`).
pub trait Shl {
    fn shl(self, rhs: i64) -> Self
}

/// Right shift operator (`lhs >> rhs` and `lhs >>= rhs`).
pub trait Shr {
    fn shr(self, rhs: i64) -> Self
}

/// Read-only indexing operator (`x[idx]`).
pub trait Index[Idx, Out] {
    fn index(self, idx: Idx) -> Out
}
