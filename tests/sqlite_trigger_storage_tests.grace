use std.fs
use std.sqlite.{Sqlite}
use std.sys
use std.str

fn trigger_cli(path: str, query: str) -> str {
    var args = StrVec.new()
    args.push(sys.find_in_path("sqlite3"))
    args.push(path)
    args.push(query)
    let code = sys.exec_capture(args)
    assert(code == 0, sys.last_stderr())
    str.trim(sys.last_stdout())
}

test "trigger catalog survives checkpoints, backups and rollback without replaying old inserts" {
    let dir = fs.make_temp_dir("grace-trigger-store-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "events.db")
    let backup = fs.path_join(dir, "backup.db")
    var db = Sqlite.open(path)
    assert db.exec("CREATE TABLE source(id INTEGER PRIMARY KEY); CREATE TABLE log(event INT)")
    assert db.wal_mode()
    assert(db.exec("CREATE TRIGGER IF NOT EXISTS OnAdd AFTER INSERT ON source BEGIN INSERT INTO log VALUES(NEW.id); END"), db.last_error())
    assert db.exec("INSERT INTO source VALUES(7)")
    assert db.exec("BEGIN; DROP TABLE source; ROLLBACK")
    let meta = db.query("SELECT name,tbl_name,rootpage,sql FROM sqlite_schema WHERE type='trigger'")
    assert meta.len() == 1 && meta.str(0,0) == "OnAdd" && meta.str(0,1) == "source" && meta.i64(0,2) == 0
    assert str.starts_with(meta.str(0,3), "CREATE TRIGGER OnAdd ")
    assert db.checkpoint() && db.backup_to(backup)
    db.close()
    var saved = Sqlite.open(backup)
    assert(saved.is_valid(), saved.last_error())
    assert saved.row_count("log") == 1
    assert saved.exec("INSERT INTO source VALUES(9)") && saved.query_i64("SELECT sum(event) FROM log") == 16
    assert saved.exec("DROP TABLE source; CREATE TABLE source(id INTEGER PRIMARY KEY); INSERT INTO source VALUES(5)")
    assert saved.query_i64("SELECT count(*) FROM sqlite_schema WHERE type='trigger'") == 0
    assert saved.row_count("log") == 2
    saved.close()
    if sys.find_in_path("sqlite3") != "" {
        assert trigger_cli(path, "PRAGMA integrity_check; INSERT INTO source VALUES(13); SELECT sum(event) FROM log") == "ok\n20"
        assert trigger_cli(backup, "PRAGMA integrity_check; SELECT count(*) FROM sqlite_schema WHERE type='trigger'") == "ok\n0"
    }
}

test "trigger changes refresh across file handles and survive CLI rewrites" {
    let dir = fs.make_temp_dir("grace-trigger-peer-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir,"peer.db")
    var a = Sqlite.open(path)
    assert a.exec("CREATE TABLE t(x INT); CREATE TABLE hits(v INT)")
    var b = Sqlite.open(path)
    var insert = b.prepare("INSERT INTO t VALUES(?)")
    assert insert.arg_i64(1).exec() == 1
    let trigger = "CREATE TRIGGER on_t AFTER INSERT ON t BEGIN INSERT INTO hits VALUES(new.x); END"
    if sys.find_in_path("sqlite3") != "" {
        let _ = trigger_cli(path, trigger)
    } else { assert a.exec(trigger) }
    assert(insert.reset().arg_i64(2).exec() == 1, b.last_error())
    assert a.query_i64("SELECT sum(v) FROM hits") == 2
    assert a.exec("DROP TRIGGER on_t")
    assert insert.reset().arg_i64(3).exec() == 1
    assert b.query_i64("SELECT sum(v) FROM hits") == 2
    a.close()
    b.close()
}

test "misidentified trigger definitions fail closed without rewriting the file" {
    let dir = fs.make_temp_dir("grace-trigger-invalid-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir,"bad.db")
    var seed = Sqlite.open(path)
    assert seed.exec("CREATE TABLE t(x); CREATE TABLE u(x); CREATE TRIGGER tr AFTER INSERT ON t BEGIN DELETE FROM t; END")
    seed.close()
    // Change the SQL body without changing the catalog owner or record length.
    var original = fs.read_bytes(path)
    var changed = false
    for i in 0..(original.len() - 10) {
        if original[i] == 79 && original.slice_str(i, 10) == "ON t BEGIN" {
            original[i + 3] = 117
            changed = true
            break
        }
    }
    assert changed && fs.write_bytes(path, original)
    var db = Sqlite.open(path)
    assert !db.is_valid()
    db.close()
    assert fs.read_bytes(path).eq(original)
}
