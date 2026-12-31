// Runtime contract tests shared by the bootstrap and native compilers.
// Keep these on the public API so the native path exercises lowering as well as
// the underlying allocator, memory operations, atomics and system calls.

use std.collections.{HashMap, SecureMap, HashSet, StrMap, Dict, Deque, BinaryHeap}
use std.hash
use std.str
use std.sync.{AtomicI64, AtomicBool, RawMutex, Mutex}

test "runtime: atomics return the previous value and CAS reports success" {
    var a = AtomicI64.new(0)
    assert(a.cas(0, 9), "first CAS")
    assert(!a.cas(0, 12), "stale expected value")
    assert(a.fetch_add(7) == 9 && a.fetch_sub(20) == 16, "atomic exchange-add")
    assert(a.load() == -4, "signed atomic load")
    a.store(0x1234567812345678)
    assert(a.load() == 0x1234567812345678, "atomic width")
    assert(a.load_relaxed() == 0x1234567812345678 && a.load_acquire() == 0x1234567812345678, "ordered loads")
    a.store_release(10)
    assert(a.swap(25) == 10 && a.load() == 25, "atomic swap")
    assert(a.fetch_or(6) == 25 && a.load() == 31, "atomic fetch_or")
    assert(a.fetch_and(15) == 31 && a.load() == 15, "atomic fetch_and")
    assert(a.fetch_xor(5) == 15 && a.load() == 10, "atomic fetch_xor")
    let flag = AtomicBool.new(false)
    assert(!flag.load() && flag.cas(false, true) && flag.load_acquire(), "AtomicBool")
    assert(flag.swap(false) && !flag.load_relaxed(), "AtomicBool swap")
    let lock = RawMutex.new()
    lock.lock()
    assert(!lock.try_lock(), "nonrecursive lock")
    lock.unlock()
    assert(lock.try_lock(), "acquire after unlock")
    lock.unlock()
    let m = Mutex[i64].new(41)
    assert(m.with_lock(|mut x| { x += 1; x }) == 42, "data-protecting Mutex[i64]")
}

test "runtime: growing from small slabs to page mappings preserves data" {
    var v = Vec[i64].with_capacity(1)
    var b = Bytes.with_capacity(1)
    for i in 0..50000 {
        v.push(i * 13 - 9)
        b.push(i)
    }
    assert(v.len() == 50000 && b.len() == 50000, "grown lengths")
    for i in 0..50000 {
        assert(v[i] == i * 13 - 9, "vector data after reallocation")
        assert(b[i] == (i & 255), "byte data after reallocation")
    }
    assert(b.count_byte(0) == 196 && b.count_byte(255) == 195, "byte lane counts")
    assert(b.find_byte(51, 52) == 307, "unaligned search")
    let z = Bytes.zeroed(8192)
    assert(z.count_byte(0) == 8192, "recycled pages must be zeroed")
}

test "runtime: unaligned endian operations and overlapping byte moves" {
    var b = Bytes.with_capacity(1)
    b.push_byte(65)
    b.push_u16_be(0x0123)
    b.push_u32_le(0x89ABCDEF)
    b.push_u64_be(0x0123456789ABCDEF)
    assert(b.read_u16_be(1) == 0x0123 && b.read_u32_le(3) == 0x89ABCDEF, "unaligned small reads")
    assert(b.read_u64_be(7) == 0x0123456789ABCDEF, "unaligned 64-bit read")
    b.write_u32_be(2, 0x10203040)
    assert(b.read_u32_le(2) == 0x40302010, "byte order")
    var t = Bytes.from_str("abcdefgh")
    t.copy_from(2, t, 0, 6)
    assert(str.eq(t.to_str(), "ababcdef"), "backward overlapping move")
    t.shift_front(2)
    assert(str.eq(t.to_str(), "abcdef"), "forward overlapping move")
}

test "runtime: string growth, sorting, parsing and formatting" {
    var sb = StringBuilder.with_capacity(1)
    sb.push_str("v=")
    sb.push_i64(-9223372036854775807 - 1)
    sb.push_byte(44)
    sb.push_f64(12.125)
    let label = sb.finish()
    sb.clear()
    assert(str.eq(label, "v=-9223372036854775808,12.125"), "independent result")
    assert(str.parse_f64_or(" -1.25e2", 0.0) == -125.0, "scientific notation")
    assert(str.parse_f64_or("invalid", 3.5) == 3.5, "float fallback")
    assert(str.parse_f64_or("1.25junk", 42.0) == 42.0, "float trailing junk")
    assert(str.parse_f64_or("1.25e+", 42.0) == 42.0, "float incomplete exponent +")
    assert(str.parse_f64_or("1.25e-", 42.0) == 42.0, "float incomplete exponent -")
    assert(str.parse_f64_or("1.25e", 42.0) == 42.0, "float bare exponent")
    assert(str.parse_f64_or("12 34", 42.0) == 42.0, "float trailing token")
    assert(str.parse_f64_or("info", 42.0) == 42.0, "info is not inf")
    assert(str.parse_f64_or("nan123", 42.0) == 42.0, "nan123 is not nan")
    assert(str.parse_i64_or("9223372036854775807", 42) == 9223372036854775807, "i64 max")
    assert(str.parse_i64_or("-9223372036854775808", 42) == -9223372036854775807 - 1, "i64 min")
    assert(str.parse_i64_or("9223372036854775808", 42) == 42, "i64 positive overflow")
    assert(str.parse_i64_or("-9223372036854775809", 42) == 42, "i64 negative overflow")
    assert(str.parse_i64_or("18446744073709551616", 42) == 42, "i64 2^64 overflow")
    assert(str.parse_i64_or("000000000000000000000042", 0) == 42, "i64 leading zeros")
    assert(str.parse_f64_bits("5e-324") == 1, "smallest subnormal")
    assert(str.parse_f64_bits("1.7976931348623157e308") == 0x7FEFFFFFFFFFFFFF, "largest finite f64")
    let tie = "1.00000000000000011102230246251565404236316680908203125"
    assert(str.parse_f64_bits(tie) == 0x3FF0000000000000, "exact midpoint rounds to even")
    assert(str.parse_f64_bits(tie + "1") == 0x3FF0000000000001, "one digit above midpoint")
    let large = str.parse_f64_or("-6.467672448721015e+268", 0.0)
    assert(str.eq(str.from_f64(large, -1), "-6.46767244872101e+268"), "compact exponent precision")
    assert(str.eq(str.from_f64(12.125, 3), "12.125"), "fixed precision")
    assert(str.eq(str.from_f64(1.125, 2), "1.12"), "round ties down to even")
    assert(str.eq(str.from_f64(1.375, 2), "1.38"), "round ties up to even")
    assert(str.eq(str.from_f64(9.999, 2), "10.00"), "carry into integer part")
    assert(str.eq(str.from_f64(1.0e20, 1), "100000000000000000000.0"), "large fixed-point integer")
    let text = str.repeat("0123456789", 5000)
    assert(str.len(text) == 50000 && str.find_from(text, "89", 49991) == 49998, "large string")
    var lines = str.split("zeta|alpha|aleph||alpha", "|")
    lines.sort()
    assert(str.eq(lines.join(":"), ":aleph:alpha:alpha:zeta"), "sorted owned strings")
}

test "runtime: hashing full words and final partial blocks" {
    let s = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    let b = Bytes.from_str(s)
    assert(hash.wyhash_u64(123, 45) == 5756639057869998579, "high multiply")
    assert(hash.wyhash_str(s, 23) == -5904813629174312881, "long WyHash")
    assert(hash.wyhash_bytes(b, 23) == hash.wyhash_str(s, 23), "bytes and string hashing")
    assert(hash.crc32c_bytes(b) == 3940135356, "CRC32C")
    assert(hash.siphash13_bytes(b, 1234, 5678) == -5555574810617237180, "SipHash-1-3")
    assert(hash.fnv1a_bytes(b) == -9089531525333264434, "FNV-1a")
}

test "runtime: map growth, tombstone reuse and string key ownership" {
    var m = HashMap.new()
    var secure = SecureMap.with_capacity(1)
    var set = HashSet.new()
    var names = StrMap.new()
    for i in 0..1024 {
        let k = i * 1024 - 100000
        m.insert(k, i)
        secure.insert(k, i)
        assert(set.insert(k) && !set.insert(k), "duplicate insert")
        names.insert(str.from_i64(k), i)
    }
    for i in 0..1024 {
        let k = i * 1024 - 100000
        assert(m.get_or(k, -1) == i && secure.get_or(k, -1) == i, "rehash")
        assert(names.get_or(str.from_i64(k), -1) == i, "string lifetime")
        if i % 2 == 0 {
            assert(m.remove(k) && set.remove(k), "remove")
        }
    }
    assert(m.len() == 512 && set.len() == 512, "tombstones excluded")
    for i in 0..1024 {
        let k = i * 1024 - 100000
        m.insert(k, i + 1)
        let _ = set.insert(k)
    }
    assert(m.len() == 1024 && m.sum_values() == 524800 && set.len() == 1024, "tombstone reuse")
    var d = Dict.new()
    d.set("port", "1")
    d.set("host", "local")
    d.set("port", "2")
    assert(str.eq(d.get("port"), "2") && d.len() == 2, "dict update")
    assert(str.eq(d.keys().join(","), "host,port"), "dict sorted keys")
}

test "runtime: deque wraparound and heap order across growth" {
    var q = Deque.with_capacity(3)
    var h = BinaryHeap.new()
    for i in 0..256 {
        q.push_back(i)
        q.push_front(-i)
        h.push((i * 37) & 255)
    }
    for i in 0..256 {
        assert(q.pop_front() == i - 255 && q.pop_back() == 255 - i, "deque ends")
        assert(h.pop() == 255 - i, "heap order")
    }
    assert(q.len() == 0 && h.len() == 0, "empty collections")
}

fn runtime_race(a: i64, b: i64) -> i64 with task.Async + Clock {
    task.race(
        { task.sleep(a); 1 },
        { task.sleep(b); 2 },
    )
}

test "runtime: deterministic races preserve captures and virtual time" {
    with task.deterministic(seed: 0) {
        assert(runtime_race(11.ms, 3.ms) == 2, "shorter branch")
        assert(runtime_race(5.ms, 5.ms) == 1, "first branch wins a tie")
        assert(Clock.now() == 8.ms, "only elapsed time advances the clock")
    }
}
