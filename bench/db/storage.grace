use std.str
use std.sys
use std.time
use std.sqlite.{Sqlite}

fn main() with fs.Read + fs.Write + env.Read {
    let path = sys.env("STORAGE_PATH")
    let mode = sys.env("STORAGE_MODE")
    assert(str.len(path) > 0, "run storage.py")
    let start = time.now_ns()
    var db = Sqlite.open(path)
    assert(db.is_valid(), db.last_error())
    assert(db.exec("PRAGMA synchronous=FULL"), "set synchronous")
    assert(db.query_i64("PRAGMA synchronous") == 2, "FULL")
    assert(db.query_str("PRAGMA journal_mode") == mode, "journal mode")
    var update = db.prepare(sql"UPDATE items SET value=? WHERE id=?")
    var read = db.prepare(sql"SELECT value FROM items WHERE id=?")
    let ready = time.now_ns()

    var i: i64 = 0
    while i < 192 {
        assert(db.begin(), "begin")
        let end = i + 16
        while i < end {
            assert(update.reset().arg_i64(10000 + i).arg_i64(i * 7919 % 2048 + 1).exec() == 1, "update")
            i += 1
        }
        assert(db.commit(), "commit")
    }
    let written = time.now_ns()

    var sum: i64 = 0
    i = 0
    assert(db.begin(), "begin read")
    while i < 20480 {
        sum += read.reset().arg_i64(i * 7919 % 2048 + 1).query_i64()
        i += 1
    }
    assert(db.commit(), "end read")
    let scanned = time.now_ns()

    if mode == "wal" { assert(db.checkpoint(), "checkpoint") }
    db.close()
    let done = time.now_ns()
    println(str.from_i64(ready - start) + " " + str.from_i64(written - ready) + " " +
        str.from_i64(scanned - written) + " " + str.from_i64(done - scanned) + " " + str.from_i64(sum))
}
