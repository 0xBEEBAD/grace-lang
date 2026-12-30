use std.fs
use std.sqlite.{Sqlite}
use std.str

test "all signed primary keys survive table promotion, rollback and reload" {
    let dir = fs.make_temp_dir("grace-rowids-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "keys.db")
    var db = Sqlite.open(path)
    assert db.exec("BEGIN; CREATE TABLE t(id INTEGER PRIMARY KEY, n INTEGER); INSERT INTO t VALUES(1,10),(2,20)")
    var put = db.prepare("INSERT INTO t VALUES(?,?)")
    var read = db.prepare("SELECT n FROM t WHERE id=?")
    var special = Vec.new()
    special.push(-9223372036854775807-1)
    special.push(0)
    special.push(72057594037927936)
    special.push(9223372036854775807)
    for i in 0..special.len() {
        assert put.reset().arg_i64(special[i]).arg_i64(i+111).exec() == 1
    }
    for i in 1..12001 { assert put.reset().arg_i64(-i).arg_i64(i).exec() == 1 }
    assert db.commit()
    for i in 1..12001 { assert read.reset().arg_i64(-i).query_i64() == i }
    assert db.exec("BEGIN; DELETE FROM t WHERE id<0; UPDATE t SET id=-19 WHERE id=1")
    assert read.reset().arg_i64(-19).query_i64() == 10
    assert db.rollback()
    assert read.reset().arg_i64(-19).query_i64() == 19
    assert !db.exec("INSERT INTO t VALUES(-19,0)")
    assert db.query_str("PRAGMA integrity_check") == "ok"
    db.close()
    var fresh = Sqlite.open_readonly(path)
    assert(fresh.is_valid(),fresh.last_error())
    var select = fresh.prepare("SELECT n FROM t WHERE id=?")
    for i in 0..special.len() {
        assert select.reset().arg_i64(special[i]).query_i64() == i+111
    }
    assert fresh.query_str("PRAGMA integrity_check") == "ok"
    fresh.close()
}

test "nonsequential keys are scoped by table even beyond 64 tables" {
    var db = Sqlite.open_memory()
    for i in 1..73 {
        let name = "t" + str.from_i64(i)
        assert db.exec("CREATE TABLE "+name+"(id INTEGER PRIMARY KEY, n INTEGER)")
        var put = db.prepare("INSERT INTO "+name+" VALUES(?,?)")
        assert put.arg_i64(999).arg_i64(i).exec() == 1
        assert put.reset().arg_i64(-1).arg_i64(100+i).exec() == 1
    }
    for i in 1..73 {
        let name = "t" + str.from_i64(i)
        assert db.query_i64("SELECT n FROM "+name+" WHERE id=999") == i
        assert db.query_i64("SELECT n FROM "+name+" WHERE id=-1") == 100+i
    }
    assert db.query_str("PRAGMA integrity_check") == "ok"
}
