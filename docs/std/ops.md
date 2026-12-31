# `std.ops`

```grace
use std.ops
```

Grace Standard Algebraic Operator Overloading Traits (`std.ops`).

Implementing any of these traits on a user struct enables the corresponding
built-in operator syntax (`+`, `-`, `*`, `/`, `%`, unary `-`, `&`, `|`, `^`,
`<<`, `>>`, `x[i]`) with zero overhead on primitives (direct monomorphized calls).

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/ops.grace)

## Traits

### `Add` · [L8](https://github.com/egoist/grace/blob/master/std/ops.grace#L8)

```grace
pub trait Add {
    fn add(self, rhs: Self) -> Self
}
```

Addition operator (`lhs + rhs` and `lhs += rhs`).

### `Sub` · [L13](https://github.com/egoist/grace/blob/master/std/ops.grace#L13)

```grace
pub trait Sub {
    fn sub(self, rhs: Self) -> Self
}
```

Subtraction operator (`lhs - rhs` and `lhs -= rhs`).

### `Mul` · [L18](https://github.com/egoist/grace/blob/master/std/ops.grace#L18)

```grace
pub trait Mul {
    fn mul(self, rhs: Self) -> Self
}
```

Multiplication operator (`lhs * rhs` and `lhs *= rhs`).

### `Div` · [L23](https://github.com/egoist/grace/blob/master/std/ops.grace#L23)

```grace
pub trait Div {
    fn div(self, rhs: Self) -> Self
}
```

Division operator (`lhs / rhs` and `lhs /= rhs`).

### `Rem` · [L28](https://github.com/egoist/grace/blob/master/std/ops.grace#L28)

```grace
pub trait Rem {
    fn rem(self, rhs: Self) -> Self
}
```

Remainder operator (`lhs % rhs` and `lhs %= rhs`).

### `Neg` · [L33](https://github.com/egoist/grace/blob/master/std/ops.grace#L33)

```grace
pub trait Neg {
    fn neg(self) -> Self
}
```

Unary negation operator (`-x`).

### `BitAnd` · [L38](https://github.com/egoist/grace/blob/master/std/ops.grace#L38)

```grace
pub trait BitAnd {
    fn bitand(self, rhs: Self) -> Self
}
```

Bitwise AND operator (`lhs & rhs` and `lhs &= rhs`).

### `BitOr` · [L43](https://github.com/egoist/grace/blob/master/std/ops.grace#L43)

```grace
pub trait BitOr {
    fn bitor(self, rhs: Self) -> Self
}
```

Bitwise OR operator (`lhs | rhs` and `lhs |= rhs`).

### `BitXor` · [L48](https://github.com/egoist/grace/blob/master/std/ops.grace#L48)

```grace
pub trait BitXor {
    fn bitxor(self, rhs: Self) -> Self
}
```

Bitwise XOR operator (`lhs ^ rhs` and `lhs ^= rhs`).

### `Shl` · [L53](https://github.com/egoist/grace/blob/master/std/ops.grace#L53)

```grace
pub trait Shl {
    fn shl(self, rhs: i64) -> Self
}
```

Left shift operator (`lhs << rhs` and `lhs <<= rhs`).

### `Shr` · [L58](https://github.com/egoist/grace/blob/master/std/ops.grace#L58)

```grace
pub trait Shr {
    fn shr(self, rhs: i64) -> Self
}
```

Right shift operator (`lhs >> rhs` and `lhs >>= rhs`).

### `Index` · [L63](https://github.com/egoist/grace/blob/master/std/ops.grace#L63)

```grace
pub trait Index[Idx, Out] {
    fn index(self, idx: Idx) -> Out
}
```

Read-only indexing operator (`x[idx]`).

