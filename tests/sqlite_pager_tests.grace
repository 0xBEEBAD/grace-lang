use std.fs
use std.sys
use std.str
use std.sqlite
use std.sqlite.{Sqlite}
use std.rt_sqlite_pager.{rollback_image}

test "independent handles serialize immediate writes and preserve deferred snapshots" {
    let dir = fs.make_temp_dir("grace-pager-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "shared.db")
    var a = Sqlite.open(path)
    var b = Sqlite.open(path)
    assert a.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT); INSERT INTO t VALUES(1,'old')")
    var q = b.prepare("SELECT v FROM t WHERE id=?")
    assert q.arg_i64(1).query_str() == "old"
    assert a.exec("BEGIN IMMEDIATE; UPDATE t SET v='new' WHERE id=1")
    assert !b.begin_immediate() && b.last_code() == sqlite.SQLITE_BUSY
    assert b.begin() && b.query_str("SELECT v FROM t") == "old"
    assert a.commit()
    assert b.query_str("SELECT v FROM t") == "old"
    assert b.exec("UPDATE t SET v='conflict'")
    assert !b.commit() && b.last_code() == sqlite.SQLITE_BUSY
    assert b.rollback() && q.reset().arg_i64(1).query_str() == "new"
    assert b.exec("BEGIN IMMEDIATE; INSERT INTO t VALUES(2,'second'); COMMIT")
    assert a.query_i64("SELECT count(*) FROM t") == 2
    a.close()
    b.close()
}

test "an interrupted full rollback journal restores every page before parsing" {
    let dir = fs.make_temp_dir("grace-undo-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "restore.db")
    var db = Sqlite.open(path)
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT)")
    var insert = db.prepare("INSERT INTO t VALUES(1,?)")
    assert insert.arg_str(str.repeat("x", 18000)).exec() == 1
    db.close()
    let original = fs.read_bytes(path)
    let undo = rollback_image(original)
    assert fs.write_bytes(path + "-journal", undo)
    assert fs.write_bytes(path, Bytes.zeroed(5632))
    assert !Sqlite.open_readonly(path).is_valid()
    var recovered = Sqlite.open(path)
    assert(recovered.is_valid(), recovered.last_error())
    assert recovered.query_i64("SELECT length(v) FROM t") == 18000
    assert fs.read_bytes(path).eq(original) && !fs.exists(path + "-journal")
    recovered.close()
    var damaged = undo.slice_copy(0, undo.len())
    damaged[damaged.len() - 1] = damaged[damaged.len() - 1] ^ 1
    assert fs.write_bytes(path + "-journal", damaged)
    assert !Sqlite.open(path).is_valid()
    assert fs.read_bytes(path).eq(original) && fs.read_bytes(path + "-journal").eq(damaged)
    if sys.find_in_path("sqlite3") != "" {
        assert fs.write_bytes(path + "-journal", undo)
        assert fs.write_bytes(path, Bytes.zeroed(5632))
        var argv = StrVec.new()
        argv.push(sys.find_in_path("sqlite3"))
        argv.push(path)
        argv.push("PRAGMA integrity_check; SELECT length(v) FROM t")
        assert(sys.exec_capture(argv) == 0, sys.last_stderr())
        assert str.trim(sys.last_stdout()) == "ok\n18000"
    }
}

test "WAL snapshots remain visible across handles and explicit checkpoints" {
    let dir = fs.make_temp_dir("grace-wal-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "wal.db")
    var db = Sqlite.open(path)
    assert(db.wal_mode(), db.last_error())
    assert db.query_str("PRAGMA journal_mode") == "wal"
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY)")
    let first = fs.read_bytes(path)
    assert fs.file_size(path + "-wal") > 32
    var reader = Sqlite.open_readonly(path)
    assert reader.is_valid() && reader.begin()
    assert db.exec("INSERT INTO t VALUES(1)")
    assert reader.query_i64("SELECT count(*) FROM t") == 0
    assert reader.commit() && reader.query_i64("SELECT count(*) FROM t") == 1
    assert fs.read_bytes(path).eq(first)
    assert db.checkpoint() && !fs.exists(path + "-wal")
    assert db.exec("PRAGMA journal_mode=DELETE")
    assert db.query_str("PRAGMA journal_mode") == "delete"
    assert reader.query_i64("SELECT count(*) FROM t") == 1
    reader.close()
    db.close()
}

test "backup respects the destination writer reservation" {
    let dir = fs.make_temp_dir("grace-backup-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY); INSERT INTO t VALUES(7)")
    let path = fs.path_join(dir, "copy.db")
    assert db.backup_to(path)
    var peer = Sqlite.open(path)
    assert peer.begin_immediate()
    assert db.exec("INSERT INTO t VALUES(8)")
    assert !db.backup_to(path)
    assert peer.query_i64("SELECT count(*) FROM t") == 1
    assert peer.rollback() && db.backup_to(path)
    assert peer.query_i64("SELECT count(*) FROM t") == 2
    peer.close()
}

test "WAL reader invalidates its cached snapshot across same-size replacement and append" {
    let dir = fs.make_temp_dir("grace-wal-mark-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "marks.db")
    var db = Sqlite.open(path)
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, n INT); INSERT INTO t VALUES(1,101)")
    assert db.wal_mode() && db.exec("UPDATE t SET n=102")
    var reader = Sqlite.open_readonly(path)
    assert reader.query_i64("SELECT n FROM t") == 102
    let size = fs.file_size(path + "-wal")
    assert db.checkpoint() && db.exec("UPDATE t SET n=103")
    assert fs.file_size(path + "-wal") == size
    assert reader.query_i64("SELECT n FROM t") == 103
    assert db.exec("UPDATE t SET n=104")
    assert reader.query_i64("SELECT n FROM t") == 104
    assert db.checkpoint() && reader.query_i64("SELECT n FROM t") == 104
    reader.close()
    db.close()
}
