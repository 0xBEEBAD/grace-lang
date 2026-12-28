// tests/stdlib_tests.grace — Comprehensive Native Test Suite for All 22 `std.*` Modules.

use std.str
use std.bytes
use std.collections
use std.math
use std.bits
use std.sort
use std.hash
use std.crypto
use std.enc
use std.json
use std.rand
use std.sync
use std.fs
use std.sys
use std.time
use std.web

test "std.math and std.bits" {
    assert popcnt_i64(0) == 0
    assert popcnt_i64(0xFF) == 8
    assert popcnt_i64(0x5555555555555555) == 32
    assert clz_i64(1) == 63
    assert ctz_i64(8) == 3
    assert rotl_i64(1, 4) == 16
    assert rotr_i64(16, 4) == 1
    assert saturating_add_i64(10, 20) == 30
    assert saturating_sub_i64(50, 20) == 30
    assert gcd_i64(48, 18) == 6
    assert lcm_i64(12, 18) == 36
    assert isqrt_i64(144) == 12
    assert clamp_i64(15, 0, 10) == 10
    assert clamp_i64(-5, 0, 10) == 0

    assert zigzag_decode(zigzag_encode(0)) == 0
    assert zigzag_decode(zigzag_encode(-1)) == -1
    assert zigzag_decode(zigzag_encode(123456)) == 123456
    assert zigzag_decode(zigzag_encode(-987654)) == -987654
    assert varint_len(0) == 1
    assert varint_len(127) == 1
    assert varint_len(128) == 2
    assert bswap32(0x12345678) == 0x78563412
}

test "std.str, StringBuilder, and StrVec" {
    assert str_len("grace") == 5
    assert str_eq("abc", "abc")
    assert !str_eq("abc", "abd")
    assert str_cmp("abc", "abd") < 0
    assert str_find("hello world", "world") == 6
    assert str_find_from("ababa", "ba", 2) == 3
    assert str_contains("grace language", "lang")
    assert str_starts_with("grace.dev", "grace")
    assert str_ends_with("grace.dev", ".dev")
    assert str_count_byte("banana", 97) == 3
    assert is_valid_utf8("Grace UTF-8 ✓")
    assert parse_i64_or("42", 0) == 42
    assert parse_i64_or("-99", 0) == -99
    assert parse_i64_or("nope", 7) == 7
    assert str_eq(str_trim("  hi \n\t "), "hi")
    assert str_eq(to_ascii_lower("GrAcE"), "grace")
    assert str_eq(to_ascii_upper("GrAcE"), "GRACE")
    assert str_eq(i64_to_str(-12345), "-12345")
    assert str_byte_at("ABC", 1) == 66
    assert str_eq(str_slice("abcdef", 1, 4), "bcd")
    assert str_eq(str_concat("gra", "ce"), "grace")
    assert str_eq(str_from_byte(65), "A")
    assert str_eq(str_replace_all("a.b.c", ".", "/"), "a/b/c")

    var sb = StringBuilder.with_capacity(32)
    sb.push_str("val=")
    sb.push_i64(2026)
    sb.push_byte(33)
    let built = sb.finish()
    assert str_eq(built, "val=2026!")

    var sv = StrVec.new()
    sv.push("charlie")
    sv.push("alpha")
    sv.push("bravo")
    sv.sort()
    assert sv.len() == 3
    assert str_eq(sv.get(0), "alpha")
    assert str_eq(sv.get(2), "charlie")
    assert str_eq(sv.join(","), "alpha,bravo,charlie")
}

test "std.bytes binary IO and SIMD search" {
    var b = Bytes.with_capacity(64)
    b.push_u32_le(0xDEADBEEF)
    b.push_u32_be(0xCAFEBABE)
    b.push_u64_le(0x0102030405060708)
    assert b.len() == 16
    assert b.read_u32_le(0) == 0xDEADBEEF
    assert b.read_u32_be(4) == 0xCAFEBABE
    assert b.read_u64_le(8) == 0x0102030405060708
    assert b.find_byte(0xFE, 0) == 5
    assert b.count_byte(0x08) == 1

    var t = Bytes.new()
    t.push_str("grace")
    assert str_eq(t.to_str(), "grace")
}

test "std.collections: Vec, HashMap, SecureMap, HashSet, StrMap, BitSet, Deque, Heap" {
    var v = Vec.with_capacity(8)
    for i in 0..10 { v.push(i * i) }
    assert v.len() == 10
    assert v[9] == 81
    assert v.pop() == 81
    assert v.len() == 9

    var hm = HashMap.new()
    hm.insert(10, 100)
    hm.insert(20, 200)
    assert hm.len() == 2
    assert hm.contains(10)
    assert hm.get_or(20, 0) == 200
    assert hm.sum_values() == 300
    let _ = hm.remove(10)
    assert hm.len() == 1

    var sm = SecureMap.new()
    sm.insert(7, 777)
    assert sm.get_or(7, 0) == 777

    var hs = HashSet.new()
    let _ = hs.insert(1)
    let _ = hs.insert(2)
    let _ = hs.insert(1)
    assert hs.len() == 2
    assert hs.contains(2)

    var strm = StrMap.new()
    strm.insert("grace", 99)
    assert strm.contains("grace")
    assert strm.get_or("grace", 0) == 99
    assert strm.get_or("missing", -1) == -1

    var bs = BitSet.new(256)
    bs.set(5)
    bs.set(130)
    assert bs.test(5)
    assert bs.test(130)
    assert !bs.test(6)
    assert bs.count() == 2
    assert bs.next_set(0) == 5
    assert bs.next_set(6) == 130

    var dq = Deque.new()
    dq.push_back(2)
    dq.push_front(1)
    dq.push_back(3)
    assert dq.len() == 3
    assert dq.pop_front() == 1
    assert dq.pop_back() == 3
    assert dq.pop_front() == 2

    var hp = BinaryHeap.new()
    hp.push(30)
    hp.push(10)
    hp.push(20)
    assert hp.pop() == 30
    assert hp.pop() == 20
    assert hp.pop() == 10
}

test "std.sort, std.hash, std.crypto, std.enc" {
    var v = Vec.new()
    v.push(42); v.push(7); v.push(99); v.push(-3); v.push(15)
    sort_i64(mut v)
    assert v[0] == -3
    assert v[4] == 99
    sort_i64_desc(mut v)
    assert v[0] == 99
    assert v[4] == -3

    // SHA-256 NIST standard vector
    let h_abc = sha256_str("abc")
    assert str_eq(h_abc, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    assert ct_eq_str(h_abc, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

    // HMAC-SHA256 RFC 4231
    let mac = hmac_sha256_str("key", "The quick brown fox jumps over the lazy dog")
    assert str_eq(mac, "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8")

    // Hex & Base64 round-trip
    assert str_eq(hex_encode_str("Grace"), "4772616365")
    let hdec = hex_decode("4772616365")
    assert str_eq(hdec.to_str(), "Grace")

    let b64 = base64_encode_str("Hello, Grace!")
    assert str_eq(b64, "SGVsbG8sIEdyYWNlIQ==")
    let bdec = base64_decode(b64)
    assert str_eq(bdec.to_str(), "Hello, Grace!")

    // CRC32C & WyHash
    assert crc32c_str("123456789") == 0xE3069283
    assert wyhash_u64(42, 0) != wyhash_u64(43, 0)
}

test "std.json, std.rand, std.sync, std.time, std.web" {
    let raw = "{\"name\":\"grace\",\"version\":1,\"fast\":true,\"nums\":[10,20,30]}"
    assert json_validate(raw)
    let doc = JsonDoc.parse(raw)
    assert doc.is_valid()
    assert str_eq(doc.get_str("name"), "grace")
    assert doc.get_i64("version") == 1
    assert doc.get_bool("fast")

    var r1 = Rng.seeded(12345)
    var r2 = Rng.seeded(12345)
    assert r1.next_i64() == r2.next_i64()
    let rv = r1.range(10, 20)
    assert rv >= 10 && rv < 20

    var atom = AtomicI64.new(5)
    assert atom.load() == 5
    assert atom.fetch_add(7) == 5
    assert atom.load() == 12
    assert atom.cas(12, 99) == 1
    assert atom.load() == 99

    let t0 = time.now_ns()
    assert t0 > 0

    assert str_eq(web_escape_html("<script>&\"'"), "&lt;script&gt;&amp;&quot;&#39;")
    assert str_eq(web_slugify("Hello, Grace 2026!"), "hello-grace-2026")
    assert str_contains(web_markdown_to_html("# Title\n\nHello **world**"), "<h1")
    assert str_contains(web_islands_runtime_js(), "grace-island")
}

test "std.fs and std.sys" {
    let tmp = path_join(sys_temp_dir(), str_concat("grace_test_", i64_to_str(sys_pid())))
    assert fs_mkdir_all(tmp)
    let f1 = path_join(tmp, "hello.txt")
    assert fs_write_text(f1, "grace self-hosted!")
    assert fs_exists(f1)
    assert fs_is_file(f1)
    assert fs_is_dir(tmp)
    assert str_eq(fs_read_text(f1), "grace self-hosted!")
    assert str_eq(path_stem(f1), "hello")
    assert str_eq(path_ext(f1), "txt")
    assert str_eq(path_parent(f1), tmp)
    let entries = fs_list_dir(tmp)
    assert entries.len() == 1
    assert str_eq(entries.get(0), "hello.txt")
    assert fs_remove_all(tmp)
    assert !fs_exists(tmp)

    assert str_len(sys_os()) > 0
    assert str_len(sys_arch()) > 0
    assert str_len(sys_cwd()) > 0
    assert sys_pid() > 0
}
