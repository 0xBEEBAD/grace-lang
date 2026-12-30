// Cross-build with --backend native --target windows-x64 and run on Windows.
use std.fs
use std.str
use std.sqlite.{Sqlite, SQLITE_BUSY}
use std.rt_fs_sys_time.{fs_temp_dir_create}

fn main() -> i64 with fs.Read + fs.Write {
    let root = fs_temp_dir_create("grace SQLite 数据 ")
    assert str.len(root) > 0
    let path = fs.path_join(root, "记录 🌏.sqlite")
    var db = Sqlite.open(path)
    assert(db.is_valid() && db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY,v TEXT)"), "new database")
    let original = fs.read_bytes(path)
    assert(original.len() == fs.file_size(path) && original.len() > 0, "complete file image")
    let alias = fs.path_join(root, "alias.sqlite")
    let snapshot = fs.path_join(root, "snapshot.sqlite")
    assert fs.hard_link(path, alias) && db.backup_to(snapshot)
    var peer = Sqlite.open(path)
    assert(peer.is_valid() && db.begin_immediate(), "reserve a writer")
    assert(!peer.begin_immediate() && peer.last_code() == SQLITE_BUSY, "deny a second writer")
    assert(db.exec("INSERT INTO t VALUES(1,'你好')") && db.commit(), "publish in place")
    let current = fs.read_bytes(path)
    assert(!current.eq(original) && fs.read_bytes(alias).eq(current), "hard link sees committed image")
    assert(peer.begin_immediate() && peer.rollback(), "commit released writer reservation")
    peer.close()
    var previous = Sqlite.open_readonly(snapshot)
    assert(previous.is_valid() && previous.row_count("t") == 0, "independent backup preserves old rows")
    previous.close()
    assert(db.begin() && db.exec("INSERT INTO t VALUES(2,'pending')"), "pending transaction")
    assert fs.write_text(path + "-wal", "fixture")
    assert(!db.commit() && db.rollback(), "preserve last good image on failed commit")
    assert fs.remove(path + "-wal")
    assert(db.wal_mode() && db.exec("INSERT INTO t VALUES(2,'WAL')"), "write WAL transaction")
    assert(fs.file_size(path + "-wal") > 32, "published WAL frames")
    var reader = Sqlite.open_readonly(path)
    assert(reader.is_valid() && reader.query_str("SELECT v FROM t WHERE id=2") == "WAL", "read committed WAL")
    reader.close()
    assert(db.checkpoint() && !fs.exists(path + "-wal"), "checkpoint removes WAL")
    let blocked = fs.path_join(root, "directory")
    assert fs.mkdir_all(blocked)
    assert(!db.backup_to(blocked) && fs.is_dir(blocked), "replacement cannot overwrite a directory")
    db.close()
    var reopened = Sqlite.open_readonly(path)
    assert(reopened.is_valid() && reopened.row_count("t") == 2, "reopen checkpointed database")
    assert(reopened.query_str("SELECT v FROM t WHERE id=2") == "WAL", "checkpoint persisted the WAL row")
    assert(reopened.query_str("SELECT v FROM t WHERE id=1") == "你好", "UTF-8 value preserved")
    reopened.close()
    assert(fs.list_dir(root).len() == 4, "no temporary files left behind")
    assert fs.remove_all(root)
    println("Win64 SQLite file checks passed")
    0
}
