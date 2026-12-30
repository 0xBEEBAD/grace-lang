// Cross-build with --backend native --target linux-arm64 or linux-arm64-musl.
// Run with qemu-aarch64-static -L <sysroot> on a non-AArch64 host.
use std.thread

extern "C" {
    fn __errno_location() -> i64
    fn dlopen(name: i64, flags: i64) -> i64
    fn dlsym(lib: i64, name: str) -> i64
}

fn main() -> i64 {
    let parent = __errno_location()
    let lib = dlopen(0, 2)
    assert parent != 0 && lib != 0
    let sym = dlsym(lib, "strlen")
    assert sym != 0
    var child = thread.spawn(|| {
        // A raw clone inherits the parent's libc thread pointer.
        assert __errno_location() != parent
        assert dlsym(lib, "strlen") == sym
        73
    })
    assert child.is_valid() && child.join() == 73
    assert __errno_location() == parent
    assert dlsym(lib, "strlen") == sym
    println("dynamic worker TLS passed")
    0
}
