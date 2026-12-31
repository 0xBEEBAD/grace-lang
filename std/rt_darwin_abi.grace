//! Default macOS Darwin platform ABI constants.
//! Cross-builds targeting iOS / iOS Simulator remap `std.rt_darwin_abi` to `std.rt_darwin_ios`.

pub const DARWIN_IS_IOS: i64 = 0

pub fn darwin_dns_fallback(host: str, ipv6: i64) -> Bytes {
    let _ = host
    let _ = ipv6
    Bytes.new()
}
