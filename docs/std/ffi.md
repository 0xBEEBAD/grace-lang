# `std.ffi`

```grace
use std.ffi
```

Safe FFI ABI Primitives (`std.ffi`).

Provides pointer-niched non-null FFI pointers (`NonNullPtr[T]`, `NonNullMut[T]`),
NUL-terminated C string views (`CStr`), and linear `must` pinned-buffer guards
(`PinnedBuf`) that prevent relocation or premature deallocation while foreign
code holds a raw pointer into Grace memory.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/ffi.grace)

## Types & Structs

### `NonNullPtr` · [L14](https://github.com/egoist/grace/blob/master/std/ffi.grace#L14)

```grace
pub copy struct NonNullPtr[T] {
    addr: u64,
}
```

Read-only non-null foreign pointer (`NonNullPtr[T]`).
Guaranteed non-zero at construction via `NonNullPtr[T].from_raw(addr)`.

### `NonNullMut` · [L45](https://github.com/egoist/grace/blob/master/std/ffi.grace#L45)

```grace
pub copy struct NonNullMut[T] {
    addr: u64,
}
```

Mutable non-null foreign pointer (`NonNullMut[T]`).
Guaranteed non-zero at construction via `NonNullMut[T].from_raw(addr)`.

### `CStr` · [L81](https://github.com/egoist/grace/blob/master/std/ffi.grace#L81)

```grace
pub struct CStr {
    buf: Bytes,
}
```

Safe NUL-terminated C string wrapper (`CStr`).
Guarantees a trailing `\0` byte and rejects interior NUL bytes on construction.

### `PinnedBuf` · [L148](https://github.com/egoist/grace/blob/master/std/ffi.grace#L148)

```grace
pub must struct PinnedBuf {
    data: Bytes,
    ptr: i64,
    byte_len: i64,
}
```

Linear (`must`) pinned-buffer FFI guard.

While a `PinnedBuf` is alive, its backing `Bytes` allocation cannot be resized,
moved, or freed by Grace code; callers MUST explicitly `.unpin()` it once foreign
code finishes accessing `.as_ptr()`.

## Methods

### `NonNullPtr.from_raw` · [L20](https://github.com/egoist/grace/blob/master/std/ffi.grace#L20)

```grace
pub fn from_raw(addr: u64) -> Option[NonNullPtr[T]]
```

Wraps a raw address, returning `.None` if `addr == 0`.

### `NonNullPtr.as_u64` · [L28](https://github.com/egoist/grace/blob/master/std/ffi.grace#L28)

```grace
pub fn as_u64(self) -> u64
```

Returns the non-zero raw machine address.

### `NonNullPtr.as_i64` · [L33](https://github.com/egoist/grace/blob/master/std/ffi.grace#L33)

```grace
pub fn as_i64(self) -> i64
```

Returns the non-zero raw address as signed `i64` for low-level syscalls/FFI.

### `NonNullPtr.byte_offset` · [L38](https://github.com/egoist/grace/blob/master/std/ffi.grace#L38)

```grace
pub fn byte_offset(self, byte_delta: i64) -> NonNullPtr[T]
```

Offsets the pointer by `byte_delta` bytes (unchecked byte stride).

### `NonNullMut.from_raw` · [L51](https://github.com/egoist/grace/blob/master/std/ffi.grace#L51)

```grace
pub fn from_raw(addr: u64) -> Option[NonNullMut[T]]
```

Wraps a raw address, returning `.None` if `addr == 0`.

### `NonNullMut.as_u64` · [L59](https://github.com/egoist/grace/blob/master/std/ffi.grace#L59)

```grace
pub fn as_u64(self) -> u64
```

Returns the non-zero raw machine address.

### `NonNullMut.as_i64` · [L64](https://github.com/egoist/grace/blob/master/std/ffi.grace#L64)

```grace
pub fn as_i64(self) -> i64
```

Returns the non-zero raw address as signed `i64`.

### `NonNullMut.as_const` · [L69](https://github.com/egoist/grace/blob/master/std/ffi.grace#L69)

```grace
pub fn as_const(self) -> NonNullPtr[T]
```

Downgrades to a read-only `NonNullPtr[T]`.

### `NonNullMut.byte_offset` · [L74](https://github.com/egoist/grace/blob/master/std/ffi.grace#L74)

```grace
pub fn byte_offset(self, byte_delta: i64) -> NonNullMut[T]
```

Offsets the pointer by `byte_delta` bytes.

### `CStr.from_bytes` · [L88](https://github.com/egoist/grace/blob/master/std/ffi.grace#L88)

```grace
pub fn from_bytes(b: Bytes) -> Option[CStr]
```

Constructs a NUL-terminated `CStr` from raw `Bytes`.
Returns `.None` if `b` contains an interior NUL (`0x00`) byte.

### `CStr.from_str` · [L103](https://github.com/egoist/grace/blob/master/std/ffi.grace#L103)

```grace
pub fn from_str(s: str) -> Option[CStr]
```

Constructs a NUL-terminated `CStr` from a Grace `str`.
Returns `.None` if `s` contains an interior NUL (`\0`) byte.

### `CStr.from_raw_ptr` · [L108](https://github.com/egoist/grace/blob/master/std/ffi.grace#L108)

```grace
pub fn from_raw_ptr(addr: i64) -> CStr
```

Copies a NUL-terminated C string from a raw non-zero memory address.

### `CStr.len` · [L125](https://github.com/egoist/grace/blob/master/std/ffi.grace#L125)

```grace
pub fn len(self) -> i64
```

Returns the length excluding the trailing NUL terminator.

### `CStr.as_ptr` · [L131](https://github.com/egoist/grace/blob/master/std/ffi.grace#L131)

```grace
pub fn as_ptr(self) -> i64
```

Returns the raw address of the NUL-terminated C byte buffer.

### `CStr.to_str` · [L136](https://github.com/egoist/grace/blob/master/std/ffi.grace#L136)

```grace
pub fn to_str(self) -> str
```

Converts the `CStr` back to a Grace `str`.

### `PinnedBuf.pin` · [L156](https://github.com/egoist/grace/blob/master/std/ffi.grace#L156)

```grace
pub fn pin(take buf: Bytes) -> PinnedBuf
```

Pins `buf` in place and returns a linear `PinnedBuf` guard.

### `PinnedBuf.as_ptr` · [L163](https://github.com/egoist/grace/blob/master/std/ffi.grace#L163)

```grace
pub fn as_ptr(self) -> i64
```

Returns the stable raw pointer to the pinned byte buffer.

### `PinnedBuf.len` · [L168](https://github.com/egoist/grace/blob/master/std/ffi.grace#L168)

```grace
pub fn len(self) -> i64
```

Returns the byte length of the pinned buffer.

### `PinnedBuf.get_byte` · [L173](https://github.com/egoist/grace/blob/master/std/ffi.grace#L173)

```grace
pub fn get_byte(self, index: i64) -> i64
```

Reads a byte at `index` inside the pinned buffer.

### `PinnedBuf.unpin` · [L179](https://github.com/egoist/grace/blob/master/std/ffi.grace#L179)

```grace
pub fn unpin(take self) -> Bytes
```

Consumes the linear `PinnedBuf` guard and returns the owned `Bytes`.

