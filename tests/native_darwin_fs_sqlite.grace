// Cross-build with --backend native --target macos-arm64 and run on Apple Silicon.
use std.fs
use std.str
use std.sys
use std.sqlite.{Sqlite, SQLITE_BUSY}
use std.rt_fs_sys_time.{fs_temp_dir_create}

fn main() -> i64 with fs.Read + fs.Write {
    let dir = fs_temp_dir_create("grace SQLite 测试 ")
    assert str.len(dir) > 0
    let path = fs.path_join(dir, "数据库 🌏.db")
    var db = Sqlite.open_fast(path)
    assert db.is_valid()
    assert db.exec(sql"CREATE TABLE items (id INTEGER PRIMARY KEY, value TEXT)")
    var ins = db.prepare(sql"INSERT INTO items (value) VALUES (?)")
    assert db.begin()
    var i: i64 = 0
    while i < 1000 {
        assert ins.reset().arg_str("数据" + str.from_i64(i)).exec() == 1
        i += 1
    }
    assert db.commit() && db.save()
    let alias = fs.path_join(dir, "alias.db")
    let snapshot = fs.path_join(dir, "before.db")
    assert fs.hard_link(path, alias) && db.backup_to(snapshot)
    var peer = Sqlite.open(path)
    assert peer.is_valid() && db.begin_immediate()
    assert !peer.begin_immediate() && peer.last_code() == SQLITE_BUSY
    assert db.rollback() && peer.begin_immediate() && peer.rollback()
    peer.close()
    assert db.exec(sql"UPDATE items SET value='最新' WHERE id=998") && db.save()
    db.close()

    assert fs.read_bytes(alias).eq(fs.read_bytes(path))
    var current = Sqlite.open_readonly(path)
    var original = Sqlite.open_readonly(snapshot)
    assert current.is_valid() && original.is_valid()
    assert current.query_i64(sql"SELECT COUNT(*) FROM items") == 1000
    assert current.query_str(sql"SELECT value FROM items WHERE id=998") == "最新"
    assert original.query_str(sql"SELECT value FROM items WHERE id=998") == "数据997"
    current.close()
    original.close()

    let cli = sys.find_in_path("sqlite3")
    if str.len(cli) > 0 {
        var args = StrVec.new()
        args.push(cli)
        args.push(path)
        args.push("PRAGMA integrity_check;")
        assert sys.exec_capture(args) == 0
        assert str.trim(sys.last_stdout()) == "ok"
    }
    assert fs.list_dir(dir).len() == 3
    assert fs.remove_all(dir)
    println("Darwin SQLite file checks passed")
    0
}
