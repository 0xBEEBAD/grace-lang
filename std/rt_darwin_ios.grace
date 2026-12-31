//! iOS and iOS Simulator Darwin platform ABI constants.

pub const DARWIN_IS_IOS: i64 = 1

extern "C" {
    fn getaddrinfo(node: i64, service: i64, hints: i64, res: i64) -> i64
    fn freeaddrinfo(res: i64)
}

// On physical iOS devices `/etc/resolv.conf` does not exist; fall back to
// libSystem's mDNSResponder-backed getaddrinfo when UDP DNS is unavailable.
pub fn darwin_dns_fallback(host: str, ipv6: i64) -> Bytes {
    let hp = __mem.ptr_of(host)
    if hp == 0 || __mem.load_u8(hp, 0) == 0 { return Bytes.new() }
    let hints = __mem.stack_alloc(48)
    __mem.memset(hints, 0, 48)
    let fam = if ipv6 != 0 { 30 } else { 2 } // AF_INET6=30, AF_INET=2
    __mem.store_u32(hints, 4, fam)
    __mem.store_u32(hints, 8, 1) // SOCK_STREAM
    let res_ptr = __mem.stack_alloc(8)
    __mem.store_i64(res_ptr, 0, 0)
    let rc = (getaddrinfo(hp, 0, hints, res_ptr) << 32) >> 32
    if rc != 0 { return Bytes.new() }
    let head = __mem.load_i64(res_ptr, 0)
    if head == 0 { return Bytes.new() }
    var out = Bytes.with_capacity(if ipv6 != 0 { 32 } else { 16 })
    var cur = head
    var guard = 0
    while cur != 0 && guard < 64 {
        let cfam = __mem.load_i32(cur, 4)
        let alen = __mem.load_u32(cur, 16)
        let addr = __mem.load_i64(cur, 32)
        if addr != 0 {
            if ipv6 == 0 && cfam == 2 && alen >= 16 {
                var i = 0
                while i < 4 { out.push(__mem.load_u8(addr, 4 + i)); i += 1 }
            } else if ipv6 != 0 && cfam == 30 && alen >= 28 {
                var i = 0
                while i < 16 { out.push(__mem.load_u8(addr, 8 + i)); i += 1 }
            }
        }
        cur = __mem.load_i64(cur, 40)
        guard += 1
    }
    freeaddrinfo(head)
    out
}
