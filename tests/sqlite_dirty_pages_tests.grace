use std.fs
use std.rt_sqlite_pager.{pager_commit, pager_commit_cached, pager_read, pager_read_cached, rollback_image}
use std.rt_sqlite_wal.{wal_apply, wal_diff, changed_pages}

fn database(pages: i64, mode: i64) -> Bytes {
    var data = Bytes.zeroed(pages * 4096)
    data.copy_from(0, Bytes.from_str("SQLite format 3"), 0, 15)
    data.write_u16_be(16, 4096)
    data[18] = mode
    data[19] = mode
    data.write_u32_be(28, pages)
    for i in 0..pages { data[i * 4096 + 110] = i + 1 }
    data
}

test "sparse WAL repairs torn page one and checkpoints only committed pages" {
    let dir = fs.make_temp_dir("grace-wal-diff-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "wal.db")
    let base = database(64, 2)
    var next = database(64, 2)
    next[42 * 4096 + 50] = 99
    assert fs.write_bytes(path, base)
    assert pager_commit(path, -1, base, next, 0, false) == 0
    let wal = fs.read_bytes(path + "-wal")
    assert wal.len() == 32 + 3 * 4120
    assert wal.read_u32_be(32) == 1 && wal.read_u32_be(32 + 4120) == 43
    assert fs.read_bytes(path).eq(base)
    var torn = base.slice_copy(0, base.len())
    torn.copy_from(0, Bytes.zeroed(512), 0, 512)
    assert fs.write_bytes(path, torn)
    assert pager_commit(path, -1, next, next, 0, true) == 0
    assert fs.read_bytes(path).eq(next) && !fs.exists(path + "-wal")
    var partial = base.slice_copy(0, base.len() - 1)
    assert !wal_apply(mut partial, wal) && partial.len() == base.len() - 1
}

test "growth and truncation retain all and only necessary WAL frames" {
    let small = database(16, 2)
    let large = database(19, 2)
    let grow = wal_diff(small, large)
    let shrink = wal_diff(large, small)
    assert grow.len() == 32 + 4 * 4120 && shrink.len() == 32 + 4120
    var db = small.slice_copy(0, small.len())
    assert wal_apply(mut db, grow.slice_copy(0, grow.len() - 1)) && db.eq(small)
    assert wal_apply(mut db, grow) && db.eq(large)
    assert wal_apply(mut db, shrink) && db.eq(small)
    var sub = database(3, 1)
    sub.write_u16_be(16, 512)
    var other = sub.slice_copy(0, sub.len())
    other[9000] = 1
    let dirty = changed_pages(sub, other, 512)
    for i in 0..24 { assert dirty[i] == (if i >= 8 && i < 16 { 0 } else { 1 }) }
}

// Independent fixture for a commit that overwrote page one and truncated
// the last two pages. SQLite's ordinary page checksums exclude page IDs.
fn shrink_journal(original: Bytes) -> Bytes {
    let full = rollback_image(original)
    var j = full.slice_copy(0, 4096 + 4104)
    j.push_bytes_slice(full, 4096 + 6 * 4104, 2 * 4104)
    j.write_u32_be(8, 3)
    j.write_u32_be(28, 0x47524331)
    var sum = ((j.read_u32_be(12) ^ 8) * 16777619) & 0xffffffff
    for i in 0..3 {
        sum = ((sum ^ j.read_u32_be(4096 + i * 4104)) * 16777619) & 0xffffffff
    }
    j.write_u32_be(32, sum)
    j
}

test "sparse rollback validates every record and missing page before restoring a truncated file" {
    let dir = fs.make_temp_dir("grace-undo-diff-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "undo.db")
    let original = database(8, 1)
    let short = database(6, 1)
    assert fs.write_bytes(path, original)
    assert pager_commit(path, -1, original, short, 0, false) == 0
    assert fs.read_bytes(path).eq(short)
    let undo = shrink_journal(original)
    var recovered = Bytes.new()
    for i in 0..3 {
        var bad = undo.slice_copy(0, undo.len())
        if i == 0 { bad.write_u32_be(4096 + 4104, 6) }
        if i == 1 { bad[bad.len() - 1] = bad[bad.len() - 1] ^ 1 }
        if i == 2 { bad[32] = bad[32] ^ 1 }
        assert fs.write_bytes(path + "-journal", bad)
        assert pager_read(path, false, 0, Bytes.new(), mut recovered) == 11
        assert fs.read_bytes(path).eq(short) && fs.read_bytes(path + "-journal").eq(bad)
    }
    assert fs.write_bytes(path + "-journal", undo)
    assert fs.write_bytes(path, database(5, 1))
    assert pager_read(path, false, 0, Bytes.new(), mut recovered) == 11
    assert fs.write_bytes(path, short)
    assert pager_read(path, false, 0, Bytes.new(), mut recovered) == 0
    assert recovered.eq(original) && !fs.exists(path + "-journal")
}

test "WAL appends preserve prior commits through torn tails and amortize checkpoint" {
    let dir = fs.make_temp_dir("grace-wal-append-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "append.db")
    let base = database(16, 2)
    var first = database(16, 2)
    first[4200] = 11
    var second = first.slice_copy(0, first.len())
    second[8300] = 22
    assert fs.write_bytes(path, base)
    assert pager_commit(path, -1, base, first, 0, false) == 0
    let prefix = fs.read_bytes(path + "-wal")
    assert pager_commit(path, -1, first, second, 0, false) == 0
    let log = fs.read_bytes(path + "-wal")
    assert log.len() == prefix.len() + 3 * 4120
    assert log.slice_eq(0, prefix.len(), prefix, 0) && fs.read_bytes(path).eq(base)
    assert pager_commit(path, -1, first, base, 0, false) == 5
    var replay = base.slice_copy(0, base.len())
    assert wal_apply(mut replay, log) && replay.eq(second)
    // Losing the entire sector shared with the append only damages padding.
    var damaged = log.slice_copy(0, log.len())
    damaged[prefix.len() / 4096 * 4096] = damaged[prefix.len() / 4096 * 4096] ^ 1
    var old = base.slice_copy(0, base.len())
    assert wal_apply(mut old, damaged) && old.eq(first)
    let torn = log.slice_copy(0, prefix.len() + 2 * 4120 - 1)
    assert fs.write_bytes(path + "-wal", torn)
    assert pager_commit(path, -1, first, second, 0, false) == 0
    assert fs.read_bytes(path).eq(first)
    assert pager_commit(path, -1, second, second, 0, true) == 0
    assert fs.read_bytes(path).eq(second) && !fs.exists(path + "-wal")
}

test "WAL checkpoints a large generation before publishing the next transaction" {
    let dir = fs.make_temp_dir("grace-wal-limit-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "limit.db")
    let base = database(2, 2)
    let large = database(256, 2)
    let small = database(4, 2)
    assert fs.write_bytes(path, base)
    assert pager_commit(path, -1, base, large, 0, false) == 0
    assert fs.file_size(path + "-wal") >= 1048576 && fs.read_bytes(path).eq(base)
    assert pager_commit(path, -1, large, small, 0, false) == 0
    assert fs.file_size(path + "-wal") < 1048576 && fs.read_bytes(path).eq(large)
    assert pager_commit(path, -1, small, small, 0, true) == 0
    assert fs.read_bytes(path).eq(small)
}

test "committed and appended WAL marks accelerate reads without bypassing write validation" {
    let dir = fs.make_temp_dir("grace-wal-own-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "own.db")
    let base = database(4, 2)
    var first = base.slice_copy(0, base.len())
    first[5000] = 1
    var second = first.slice_copy(0, first.len())
    second[8500] = 2
    assert fs.write_bytes(path, base)
    var mark = Bytes.new()
    var image = Bytes.new()
    assert pager_commit_cached(path, -1, base, first, 0, false, mut mark) == 0
    assert mark.len() == 24 && mark.read_u64_be(0) == fs.file_size(path + "-wal")
    assert pager_read_cached(path, false, 0, first, mut image, mut mark) == -1 && image.len() == 0
    let stale = mark.slice_copy(0, mark.len())
    assert pager_commit_cached(path, -1, first, second, 0, false, mut mark) == 0
    assert pager_read_cached(path, false, 0, second, mut image, mut mark) == -1
    assert !mark.eq(stale)
    assert pager_commit_cached(path, -1, first, base, 0, false, mut mark) == 5 && mark.len() == 0
    assert pager_read_cached(path, false, 0, first, mut image, mut mark) == 0 && image.eq(second)
    assert pager_commit_cached(path, -1, second, second, 0, true, mut mark) == 0 && mark.len() == 0
    assert fs.read_bytes(path).eq(second)
}
