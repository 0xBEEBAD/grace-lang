//! Safe FFI ABI Primitives (`std.ffi`).
//!
//! Provides pointer-niched non-null FFI pointers (`NonNullPtr[T]`, `NonNullMut[T]`),
//! NUL-terminated C string views (`CStr`), and linear `must` pinned-buffer guards
//! (`PinnedBuf`) that prevent relocation or premature deallocation while foreign
//! code holds a raw pointer into Grace memory.

use __mem
use std.prelude.{Option}
use std.str

/// Read-only non-null foreign pointer (`NonNullPtr[T]`).
/// Guaranteed non-zero at construction via `NonNullPtr[T].from_raw(addr)`.
pub copy struct NonNullPtr[T] {
    addr: u64,
}

impl[T] NonNullPtr[T] {
    /// Wraps a raw address, returning `.None` if `addr == 0`.
    pub fn from_raw(addr: u64) -> Option[NonNullPtr[T]] {
        if addr == 0 {
            return Option[NonNullPtr[T]].None
        }
        Option[NonNullPtr[T]].Some(NonNullPtr[T] { addr: addr })
    }

    /// Returns the non-zero raw machine address.
    pub fn as_u64(self) -> u64 {
        self.addr
    }

    /// Returns the non-zero raw address as signed `i64` for low-level syscalls/FFI.
    pub fn as_i64(self) -> i64 {
        self.addr as i64
    }

    /// Offsets the pointer by `byte_delta` bytes (unchecked byte stride).
    pub fn byte_offset(self, byte_delta: i64) -> NonNullPtr[T] {
        NonNullPtr[T] { addr: ((self.addr as i64) + byte_delta) as u64 }
    }
}

/// Mutable non-null foreign pointer (`NonNullMut[T]`).
/// Guaranteed non-zero at construction via `NonNullMut[T].from_raw(addr)`.
pub copy struct NonNullMut[T] {
    addr: u64,
}

impl[T] NonNullMut[T] {
    /// Wraps a raw address, returning `.None` if `addr == 0`.
    pub fn from_raw(addr: u64) -> Option[NonNullMut[T]] {
        if addr == 0 {
            return Option[NonNullMut[T]].None
        }
        Option[NonNullMut[T]].Some(NonNullMut[T] { addr: addr })
    }

    /// Returns the non-zero raw machine address.
    pub fn as_u64(self) -> u64 {
        self.addr
    }

    /// Returns the non-zero raw address as signed `i64`.
    pub fn as_i64(self) -> i64 {
        self.addr as i64
    }

    /// Downgrades to a read-only `NonNullPtr[T]`.
    pub fn as_const(self) -> NonNullPtr[T] {
        NonNullPtr[T] { addr: self.addr }
    }

    /// Offsets the pointer by `byte_delta` bytes.
    pub fn byte_offset(self, byte_delta: i64) -> NonNullMut[T] {
        NonNullMut[T] { addr: ((self.addr as i64) + byte_delta) as u64 }
    }
}

/// Safe NUL-terminated C string wrapper (`CStr`).
/// Guarantees a trailing `\0` byte and rejects interior NUL bytes on construction.
pub struct CStr {
    buf: Bytes,
}

impl CStr {
    /// Constructs a NUL-terminated `CStr` from raw `Bytes`.
    /// Returns `.None` if `b` contains an interior NUL (`0x00`) byte.
    pub fn from_bytes(b: Bytes) -> Option[CStr] {
        let n = b.len()
        var i: i64 = 0
        while i < n {
            if b[i] == 0 { return .None }
            i += 1
        }
        var out = Bytes.with_capacity(n + 1)
        if n > 0 { out.push_bytes_slice(b, 0, n) }
        out.push(0)
        .Some(CStr { buf: out })
    }

    /// Constructs a NUL-terminated `CStr` from a Grace `str`.
    /// Returns `.None` if `s` contains an interior NUL (`\0`) byte.
    pub fn from_str(s: str) -> Option[CStr] {
        CStr.from_bytes(Bytes.from_str(s))
    }

    /// Copies a NUL-terminated C string from a raw non-zero memory address.
    pub fn from_raw_ptr(addr: i64) -> CStr {
        var out = Bytes.new()
        if addr != 0 {
            var i: i64 = 0
            while true {
                let ch = __mem.load_u8(addr, i)
                out.push(ch)
                if ch == 0 { break }
                i += 1
            }
        } else {
            out.push(0)
        }
        CStr { buf: out }
    }

    /// Returns the length excluding the trailing NUL terminator.
    pub fn len(self) -> i64 {
        let n = self.buf.len()
        if n > 0 { n - 1 } else { 0 }
    }

    /// Returns the raw address of the NUL-terminated C byte buffer.
    pub fn as_ptr(self) -> i64 {
        __mem.load_i64(self.buf as i64, 0)
    }

    /// Converts the `CStr` back to a Grace `str`.
    pub fn to_str(self) -> str {
        let p = self.as_ptr()
        if p == 0 { return "" }
        __mem.str_from_ptr(p)
    }
}

/// Linear (`must`) pinned-buffer FFI guard.
///
/// While a `PinnedBuf` is alive, its backing `Bytes` allocation cannot be resized,
/// moved, or freed by Grace code; callers MUST explicitly `.unpin()` it once foreign
/// code finishes accessing `.as_ptr()`.
pub must struct PinnedBuf {
    data: Bytes,
    ptr: i64,
    byte_len: i64,
}

impl PinnedBuf {
    /// Pins `buf` in place and returns a linear `PinnedBuf` guard.
    pub fn pin(take buf: Bytes) -> PinnedBuf {
        let n = buf.len()
        let p = if n > 0 { __mem.load_i64(buf as i64, 0) } else { 0 }
        PinnedBuf { data: take buf, ptr: p, byte_len: n }
    }

    /// Returns the stable raw pointer to the pinned byte buffer.
    pub fn as_ptr(self) -> i64 {
        self.ptr
    }

    /// Returns the byte length of the pinned buffer.
    pub fn len(self) -> i64 {
        self.byte_len
    }

    /// Reads a byte at `index` inside the pinned buffer.
    pub fn get_byte(self, index: i64) -> i64 {
        if index < 0 || index >= self.byte_len { return 0 }
        self.data[index]
    }

    /// Consumes the linear `PinnedBuf` guard and returns the owned `Bytes`.
    pub fn unpin(take self) -> Bytes {
        self.data
    }
}
