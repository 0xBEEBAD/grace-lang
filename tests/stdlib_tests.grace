// tests/stdlib_tests.grace — Comprehensive Native Test Suite for All 22 `std.*` Modules.

use std.str
use std.bytes
use std.collections
use std.collections.{HashMap, SecureMap, HashSet, StrMap, Deque, BinaryHeap}
use std.math
use std.bits
use std.bits.{BitSet}
use std.sort
use std.hash
use std.crypto
use std.enc
use std.json
use std.json.{JsonDoc}
use std.rand
use std.rand.{Rng}
use std.sync
use std.sync.{AtomicI64}
use std.fs
use std.sys
use std.time
use std.web

test "std.math and std.bits" {
    assert math.popcnt(0) == 0
    assert math.popcnt(0xFF) == 8
    assert math.popcnt(0x5555555555555555) == 32
    assert math.clz(1) == 63
    assert math.ctz(8) == 3
    assert math.rotl(1, 4) == 16
    assert math.rotr(16, 4) == 1
    assert math.saturating_add(10, 20) == 30
    assert math.saturating_sub(50, 20) == 30
    assert math.gcd(48, 18) == 6
    assert math.lcm(12, 18) == 36
    assert math.isqrt(144) == 12
    assert math.clamp(15, 0, 10) == 10
    assert math.clamp(-5, 0, 10) == 0

    assert bits.zigzag_decode(bits.zigzag_encode(0)) == 0
    assert bits.zigzag_decode(bits.zigzag_encode(-1)) == -1
    assert bits.zigzag_decode(bits.zigzag_encode(123456)) == 123456
    assert bits.zigzag_decode(bits.zigzag_encode(-987654)) == -987654
    assert bits.varint_len(0) == 1
    assert bits.varint_len(127) == 1
    assert bits.varint_len(128) == 2
    assert bits.bswap32(0x12345678) == 0x78563412
}

test "std.str, StringBuilder, and StrVec" {
    assert str.len("grace") == 5
    assert str.eq("abc", "abc")
    assert !str.eq("abc", "abd")
    assert str.cmp("abc", "abd") < 0
    assert str.find("hello world", "world") == 6
    assert str.find_from("ababa", "ba", 2) == 3
    assert str.contains("grace language", "lang")
    assert str.starts_with("grace.dev", "grace")
    assert str.ends_with("grace.dev", ".dev")
    assert str.count_byte("banana", 97) == 3
    assert str.is_valid_utf8("Grace UTF-8 ✓")
    assert str.parse_i64_or("42", 0) == 42
    assert str.parse_i64_or("-99", 0) == -99
    assert str.parse_i64_or("nope", 7) == 7
    assert str.eq(str.trim("  hi \n\t "), "hi")
    assert str.eq(str.to_lower("GrAcE"), "grace")
    assert str.eq(str.to_upper("GrAcE"), "GRACE")
    assert str.eq(str.from_i64(-12345), "-12345")
    assert str.byte_at("ABC", 1) == 66
    assert str.eq(str.slice("abcdef", 1, 4), "bcd")
    assert str.eq(str.concat("gra", "ce"), "grace")
    assert str.eq(str.from_byte(65), "A")
    assert str.eq(str.replace_all("a.b.c", ".", "/"), "a/b/c")

    var sb = StringBuilder.with_capacity(32)
    sb.push_str("val=")
    sb.push_i64(2026)
    sb.push_byte(33)
    let built = sb.finish()
    assert str.eq(built, "val=2026!")

    var sv = StrVec.new()
    sv.push("charlie")
    sv.push("alpha")
    sv.push("bravo")
    sv.sort()
    assert sv.len() == 3
    assert str.eq(sv.get(0), "alpha")
    assert str.eq(sv.get(2), "charlie")
    assert str.eq(sv.join(","), "alpha,bravo,charlie")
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
    assert str.eq(t.to_str(), "grace")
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
    sort.asc(mut v)
    assert v[0] == -3
    assert v[4] == 99
    sort.desc(mut v)
    assert v[0] == 99
    assert v[4] == -3

    // SHA-256 NIST standard vector
    let h_abc = crypto.sha256_str("abc")
    assert str.eq(h_abc, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    assert crypto.ct_eq_str(h_abc, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

    // HMAC-SHA256 RFC 4231
    let mac = crypto.hmac_sha256_str("key", "The quick brown fox jumps over the lazy dog")
    assert str.eq(mac, "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8")

    // Hex & Base64 round-trip
    assert str.eq(enc.hex_encode_str("Grace"), "4772616365")
    let hdec = enc.hex_decode("4772616365")
    assert str.eq(hdec.to_str(), "Grace")

    let b64 = enc.base64_encode_str("Hello, Grace!")
    assert str.eq(b64, "SGVsbG8sIEdyYWNlIQ==")
    let bdec = enc.base64_decode(b64)
    assert str.eq(bdec.to_str(), "Hello, Grace!")

    // CRC32C & WyHash
    assert hash.crc32c_str("123456789") == 0xE3069283
    assert hash.wyhash_u64(42, 0) != hash.wyhash_u64(43, 0)
}

test "std.json, std.rand, std.sync, std.time, std.web" {
    let raw = "{\"name\":\"grace\",\"version\":1,\"fast\":true,\"nums\":[10,20,30]}"
    assert json.validate(raw)
    let doc = JsonDoc.parse(raw)
    assert doc.is_valid()
    assert str.eq(doc.get_str("name"), "grace")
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

    assert str.eq(web.escape_html("<script>&\"'"), "&lt;script&gt;&amp;&quot;&#39;")
    assert str.eq(web.slugify("Hello, Grace 2026!"), "hello-grace-2026")
    assert str.contains(web.markdown_to_html("# Title\n\nHello **world**"), "<h1")
    assert str.contains(web.islands_runtime_js(), "grace-island")
}

test "std.fs and std.sys" {
    let tmp = fs.path_join(sys.temp_dir(), str.concat("grace_test_", str.from_i64(sys.pid())))
    assert fs.mkdir_all(tmp)
    let f1 = fs.path_join(tmp, "hello.txt")
    assert fs.write_text(f1, "grace self-hosted!")
    assert fs.exists(f1)
    assert fs.is_file(f1)
    assert fs.is_dir(tmp)
    assert str.eq(fs.read_text(f1), "grace self-hosted!")
    assert str.eq(fs.path_stem(f1), "hello")
    assert str.eq(fs.path_ext(f1), "txt")
    assert str.eq(fs.path_parent(f1), tmp)
    let entries = fs.list_dir(tmp)
    assert entries.len() == 1
    assert str.eq(entries.get(0), "hello.txt")
    assert fs.remove_all(tmp)
    assert !fs.exists(tmp)

    assert str.len(sys.os()) > 0
    assert str.len(sys.arch()) > 0
    assert str.len(sys.cwd()) > 0
    assert sys.pid() > 0
}
