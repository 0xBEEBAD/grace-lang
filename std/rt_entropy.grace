// Read entropy from the target OS. Never return partially filled output.
use std.rt_os.{os_getrandom}
use std.rt_alloc.{grace_trap}

pub fn grace_crypto_fill_random(mut b: Bytes) {
    let n = b.len()
    if n > 0 && os_getrandom(__mem.load_i64(__mem.ptr_of(b)), n) != n {
        grace_trap(__mem.ptr_of("entropy"), __mem.ptr_of("OS random source failed"))
    }
}

pub fn grace_crypto_random_bytes(n: i64) -> Bytes {
    var b = Bytes.zeroed(n)
    grace_crypto_fill_random(mut b)
    b
}
