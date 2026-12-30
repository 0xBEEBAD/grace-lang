use std.enc
use std.rt_sqlite_wal.{wal_apply, wal_encode}

// SQLite-generated WAL (512-byte pages) from CREATE TABLE t(v), separate
// INSERTs of 41 and 42, then PRAGMA user_version=7. The big-endian variant
// uses the same salts and payloads with independently computed checksums.
// Keep the empty spans implicit to avoid a binary test dependency.
fn fixture_page(index: i64) -> Bytes {
    var page = Bytes.zeroed(512)
    if index == 0 || index == 4 {
        let header = enc.hex_decode(
            "53514c69746520666f726d617420330002000202004020200000000200000002" +
            "0000000000000000000000010000000400000000000000000000000100000000" +
            "0000000000000000000000000000000000000000000000000000000000000002" +
            "002e99b10d0000000101df0001df"
        )
        page.copy_from(0, header, 0, 110)
        let schema = enc.hex_decode("1f0106170f0f012f7461626c65747402435245415445205441424c452074287629")
        page.copy_from(479, schema, 0, 33)
        if index == 4 { page.write_u32_be(60, 7) }
    } else if index == 1 {
        page[0] = 13
        page[5] = 2
    } else if index == 2 {
        page.copy_from(0, enc.hex_decode("0d0000000101fb0001fb"), 0, 10)
        page.copy_from(507, enc.hex_decode("0301020129"), 0, 5)
    } else {
        page.copy_from(0, enc.hex_decode("0d0000000201f60001fb01f6"), 0, 12)
        page.copy_from(502, enc.hex_decode("030202012a0301020129"), 0, 10)
    }
    page
}

fn fixture_header(big: bool) -> Bytes {
    if big { return enc.hex_decode("377f0683002de2180000020000000000aa4fedd2067d1c41c054b8a96daaaea3") }
    enc.hex_decode("377f0682002de2180000020000000000aa4fedd2067d1c41a7b852bda0aea768")
}

fn fixture_wal(big: bool) -> Bytes {
    var wal = fixture_header(big)
    let checks = if big {
        "2f33142ca7472ae1dd8cbfedd6b4782fed7e7634cf2387000b9f0ea94367949e7decc6b0187cece3"
    } else {
        "ca6f25f587aad9c8e3e3bf3b8b712ddcf929f7307bf8ef003530ada05893e63655ba9ebdc8c47f1b"
    }
    let sums = enc.hex_decode(checks)
    for i in 0..5 {
        wal.push_u32_be(if i == 0 || i == 4 { 1 } else { 2 })
        wal.push_u32_be(if i == 0 { 0 } else { 2 })
        wal.push_u64_be(0xaa4fedd2067d1c41)
        wal.push_bytes_slice(sums, i * 8, 8)
        wal.push_bytes(fixture_page(i))
    }
    wal
}

fn snapshot(first: i64, second: i64) -> Bytes {
    var db = fixture_page(first)
    db.push_bytes(fixture_page(second))
    db
}

test "SQLite WAL replays both checksum orders and takes the last committed copy of each page" {
    let before = snapshot(0, 1)
    let after = snapshot(4, 3)
    for n in 0..2 {
        let wal = fixture_wal(n == 1)
        var db = Bytes.new()
        assert wal_apply(mut db, wal) && db.eq(after)
        assert wal_apply(mut db, wal) && db.eq(after)
        var torn = Bytes.from_str("damaged checkpoint")
        assert wal_apply(mut torn, wal) && torn.eq(after)
        var truncated = before.slice_copy(0, 985)
        assert wal_apply(mut truncated, wal) && truncated.eq(after)
    }
}

test "SQLite WAL ignores uncommitted pages and never resumes after a torn or stale frame" {
    let wal = fixture_wal(false)
    let original = snapshot(4, 3)
    let created = snapshot(0, 1)
    let one = snapshot(0, 2)
    let both = snapshot(0, 3)
    for n in 0..5 {
        // Cut one byte before each complete frame. In particular the first
        // CREATE TABLE page is valid but cannot be seen without its commit.
        var db = original.slice_copy(0, original.len())
        assert wal_apply(mut db, wal.slice_copy(0, 32 + (n + 1) * 536 - 1))
        if n < 2 { assert db.eq(original) }
        else if n == 2 { assert db.eq(created) }
        else if n == 3 { assert db.eq(one) }
        else { assert db.eq(both) }
    }
    // Damage every class of field in frame 4. The later page-one commit
    // must be ignored even if its own salt and checksum remain intact.
    for i in 0..25 {
        var broken = wal.slice_copy(0, wal.len())
        let off = 32 + 3 * 536 + i
        broken[off] = broken[off] ^ 1
        var db = Bytes.new()
        assert wal_apply(mut db, broken) && db.eq(one)
    }
    var extra = wal.slice_copy(0, wal.len())
    extra.push_bytes(wal)
    var db = Bytes.new()
    assert wal_apply(mut db, extra) && db.eq(original)
}

fn single_frame(header: str) -> Bytes {
    var wal = fixture_header(false)
    wal.push_bytes(enc.hex_decode(header))
    wal.push_bytes(fixture_page(3))
    wal
}

test "SQLite WAL allows sparse updates and rejects missing pages, huge commits and malformed headers atomically" {
    let old = snapshot(0, 1)
    var db = old.slice_copy(0, old.len())
    assert wal_apply(mut db, Bytes.new()) && db.eq(old)
    assert wal_apply(mut db, fixture_header(false)) && db.eq(old)
    let pending = single_frame("0000000200000000aa4fedd2067d1c416e6095f2a58f3fd9")
    assert wal_apply(mut db, pending) && db.eq(old)
    let page_two = single_frame("0000000200000002aa4fedd2067d1c41f86095f2698f3fd9")
    var damaged = Bytes.from_str("bad header")
    assert !wal_apply(mut damaged, page_two) && damaged.to_str() == "bad header"
    assert wal_apply(mut db, page_two) && db.eq(snapshot(0, 3))
    let valid = fixture_wal(false)
    for i in 0..32 {
        var broken = valid.slice_copy(0, valid.len())
        broken[i] = broken[i] ^ 1
        assert !wal_apply(mut db, broken)
        if i > 0 { assert !wal_apply(mut db, valid.slice_copy(0, i)) }
    }
    // Correctly checksummed but structurally impossible records.
    assert !wal_apply(mut db, enc.hex_decode("377f0682002de2180000020100000000aa4fedd2067d1c41a9b852bda3aea768"))
    assert !wal_apply(mut db, single_frame("00000002fffffffeaa4fedd2067d1c41fa816b2d78e374f7"))
    assert !wal_apply(mut db, single_frame("00000002ffffffffaa4fedd2067d1c41bf816b2d5ae374f7"))
    assert !wal_apply(mut db, single_frame("0000000100000002aa4fedd2067d1c41166095f2c28f3fd9"))
    assert db.eq(snapshot(0, 3))
}

test "SQLite WAL creates one fresh transaction for all legal page sizes and restores across page-size changes" {
    var size = 512
    while size <= 65536 {
        var image = Bytes.zeroed(3 * size)
        image.copy_from(0, fixture_page(0), 0, 512)
        image.write_u16_be(16, if size == 65536 { 1 } else { size })
        image.write_u32_be(28, 3)
        image[size + 42] = 0xe7
        image[3 * size - 1] = 0x19
        let wal = wal_encode(image)
        let stride = size + 24
        assert wal.len() == 32 + 3 * stride
        assert wal.read_u32_be(4) == 3007000 && wal.read_u32_be(8) == size
        assert wal.read_u64_be(16) != wal_encode(image).read_u64_be(16)
        for i in 0..3 {
            let pos = 32 + stride * i
            assert wal.read_u32_be(pos) == i + 1
            assert wal.read_u32_be(pos + 4) == (if i == 2 { 3 } else { 0 })
            assert wal.read_u64_be(pos + 8) == wal.read_u64_be(16)
            assert wal.slice_eq(pos + 24, size, image, size * i)
        }
        var base = snapshot(0, 2)
        let initial = base.slice_copy(0, base.len())
        assert wal_apply(mut base, wal.slice_copy(0, wal.len() - 1)) && base.eq(initial)
        assert wal_apply(mut base, wal) && base.eq(image)
        assert wal_apply(mut base, wal_encode(initial)) && base.eq(initial)
        size *= 2
    }
    assert wal_encode(Bytes.new()).len() == 0
    assert wal_encode(Bytes.zeroed(4096)).len() == 0
    var torn = fixture_page(0)
    torn.push(0)
    assert wal_encode(torn).len() == 0
}
