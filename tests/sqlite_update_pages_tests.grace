use std.str
use std.sys
use std.fs
use std.sqlite.{Sqlite}

test "file updates preserve B-tree shape and rebuild resized and indexed records" {
    let dir = fs.make_temp_dir("grace-db-update-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "items.db")
    var db = Sqlite.open(path)
    assert db.exec("BEGIN; CREATE TABLE items(id INTEGER PRIMARY KEY, n INTEGER, label TEXT UNIQUE)")
    var insert = db.prepare("INSERT INTO items VALUES(?,?,?)")
    for i in 0..2000 {
        assert insert.reset().arg_i64(i-1000).arg_i64(500).arg_i64(i).exec() == 1
    }
    assert db.commit()
    let original = fs.read_bytes(path)
    assert db.exec("BEGIN; UPDATE items SET n=501 WHERE id=-999; UPDATE items SET n=502 WHERE id=999; COMMIT")
    let after = fs.read_bytes(path)
    assert original.len() == after.len()
    var changed = 0
    for i in 0..(after.len()/4096) {
        if !original.slice_eq(i*4096,4096,after,i*4096) { changed += 1 }
    }
    assert changed == 3
    db.close()
    var fresh = Sqlite.open(path)
    assert fresh.query_i64("SELECT n FROM items WHERE id=-999") == 501
    assert fresh.query_i64("SELECT n FROM items WHERE id=999") == 502
    assert fresh.exec("UPDATE items SET n=999999999999 WHERE id=0")
    assert fresh.exec("UPDATE items SET label='abcd' WHERE id=1")
    assert fresh.exec("BEGIN; UPDATE items SET n=504 WHERE id=1; SAVEPOINT s; UPDATE items SET n=506 WHERE id=1; ROLLBACK TO s; COMMIT")
    fresh.close()
    var last = Sqlite.open_readonly(path)
    assert(last.is_valid(), last.last_error())
    assert last.query_i64("SELECT n FROM items WHERE id=0") == 999999999999
    assert last.query_i64("SELECT n FROM items WHERE label='abcd'") == 504
    last.close()
}

test "resized records share leaf space without disturbing adjacent overflow pages" {
    let dir = fs.make_temp_dir("grace-db-repack-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "repack.db")
    var db = Sqlite.open(path)
    assert db.exec("BEGIN; CREATE TABLE items(id INTEGER PRIMARY KEY, t TEXT, n INT)")
    var ins = db.prepare("INSERT INTO items VALUES(?,?,?)")
    for i in 0..1500 {
        let width = if i == 1 { 10000 } else if i == 2 { 400 } else { 20 }
        assert ins.reset().arg_i64(i-4).arg_str(str.repeat("a",width)).arg_i64(7).exec() == 1
    }
    assert db.commit() && db.wal_mode()
    let original = fs.read_bytes(path)
    var update = db.prepare("UPDATE items SET t=? WHERE id=?")
    assert db.begin()
    assert update.reset().arg_str(str.repeat("b",300)).arg_i64(-4).exec() == 1
    assert update.reset().arg_str("").arg_i64(-2).exec() == 1
    assert update.reset().arg_str(str.repeat("c",240)).arg_i64(-4).exec() == 1
    assert db.exec("UPDATE items SET n=8 WHERE id=-1")
    assert db.commit()
    // Only the file header and a single leaf changed, plus the safety frame.
    assert fs.file_size(path+"-wal") == 32 + 3*4120
    assert db.checkpoint()
    let changed = fs.read_bytes(path)
    assert changed.len() == original.len()
    var count = 0
    for i in 0..(changed.len()/4096) {
        if !original.slice_eq(i*4096,4096,changed,i*4096) { count += 1 }
    }
    assert count == 2
    db.close()
    var ro = Sqlite.open_readonly(path)
    assert(ro.is_valid(),ro.last_error())
    assert ro.query_str("SELECT t FROM items WHERE id=-4") == str.repeat("c",240)
    assert ro.query_str("SELECT t FROM items WHERE id=-3") == str.repeat("a",10000)
    assert ro.query_i64("SELECT length(t) FROM items WHERE id=-2") == 0
    assert ro.query_i64("SELECT n FROM items WHERE id=-1") == 8
    ro.close()
    if sys.find_in_path("sqlite3") != "" {
        var args = StrVec.new()
        args.push(sys.find_in_path("sqlite3")); args.push(path)
        args.push("PRAGMA integrity_check; SELECT id,length(t),n FROM items WHERE id<0 ORDER BY id")
        assert sys.exec_capture(args) == 0
        assert str.trim(sys.last_stdout()) == "ok\n-4|240|7\n-3|10000|7\n-2|0|7\n-1|20|8"
    }
}
