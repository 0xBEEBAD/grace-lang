// compiler/embedded.grace — Self-contained embedded stdlib (24 modules) & native C runtime (6 files).
//
// Embedded at compile time via `include_str(...)` directly into `.rodata`, so the
// self-hosted `grace` binary runs standalone from any directory with zero external files.

use std.str

pub const GRACE_VERSION: str = "0.2.1"

pub fn embedded_std_source(name: str) -> str {
    if str_eq(name, "prelude")     { return include_str("std/prelude.grace") }
    if str_eq(name, "effects")     { return include_str("std/effects.grace") }
    if str_eq(name, "mem")         { return include_str("std/mem.grace") }
    if str_eq(name, "math")        { return include_str("std/math.grace") }
    if str_eq(name, "bits")        { return include_str("std/bits.grace") }
    if str_eq(name, "bytes")       { return include_str("std/bytes.grace") }
    if str_eq(name, "str")         { return include_str("std/str.grace") }
    if str_eq(name, "collections") { return include_str("std/collections.grace") }
    if str_eq(name, "sort")        { return include_str("std/sort.grace") }
    if str_eq(name, "hash")        { return include_str("std/hash.grace") }
    if str_eq(name, "crypto")      { return include_str("std/crypto.grace") }
    if str_eq(name, "enc")         { return include_str("std/enc.grace") }
    if str_eq(name, "json")        { return include_str("std/json.grace") }
    if str_eq(name, "io")          { return include_str("std/io.grace") }
    if str_eq(name, "fs")          { return include_str("std/fs.grace") }
    if str_eq(name, "time")        { return include_str("std/time.grace") }
    if str_eq(name, "rand")        { return include_str("std/rand.grace") }
    if str_eq(name, "sync")        { return include_str("std/sync.grace") }
    if str_eq(name, "test")        { return include_str("std/test.grace") }
    if str_eq(name, "web")         { return include_str("std/web.grace") }
    if str_eq(name, "http")        { return include_str("std/http.grace") }
    if str_eq(name, "sys")         { return include_str("std/sys.grace") }
    if str_eq(name, "cli")         { return include_str("std/cli.grace") }
    if str_eq(name, "regex")       { return include_str("std/regex.grace") }
    ""
}

pub fn embedded_has_std(name: str) -> bool {
    str_len(embedded_std_source(name)) > 0
}

pub fn embedded_full_runtime_c() -> str {
    var sb = StringBuilder.with_capacity(240000)
    sb.push_str(include_str("runtime/core.c"))
    sb.push_byte(10)
    sb.push_str(include_str("runtime/swisstable.c"))
    sb.push_byte(10)
    sb.push_str(include_str("runtime/sort_crypto_enc.c"))
    sb.push_byte(10)
    sb.push_str(include_str("runtime/text_json_sys.c"))
    sb.push_byte(10)
    sb.push_str(include_str("runtime/web_http.c"))
    sb.push_byte(10)
    sb.push_str(include_str("runtime/sys_cli.c"))
    sb.push_byte(10)
    sb.finish()
}
