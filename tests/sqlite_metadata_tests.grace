use std.sqlite.{Sqlite}
use std.fs

test "SQLite index metadata identifies automatic and user indexes and auxiliary rowids" {
    var db = Sqlite.open_memory()
    assert db.query_i64("PRAGMA schema_version") == 0
    assert db.exec("CREATE TABLE data(k TEXT PRIMARY KEY, v INTEGER UNIQUE, n TEXT)")
    assert db.query_i64("PRAGMA schema_version") == 1
    assert db.exec("CREATE INDEX by_name ON data(n)")
    let list = db.query("PRAGMA index_list(data)")
    assert list.len() == 3 && list.str(0,1) == "by_name" && list.str(0,3) == "c"
    assert list.str(1,3) == "u" && list.str(2,3) == "pk"
    let info = db.query("PRAGMA index_info('by_name')")
    assert info.len() == 1 && info.i64(0,1) == 2 && info.str(0,2) == "n"
    let xinfo = db.query("PRAGMA index_xinfo(by_name)")
    assert xinfo.len() == 2 && xinfo.i64(1,1) == -1 && xinfo.is_null(1,2) && xinfo.i64(1,5) == 0
    assert db.query("PRAGMA table_xinfo(data)").col_count() == 7
    assert db.query_str("PRAGMA encoding") == "UTF-8"
    assert db.exec("BEGIN; DROP INDEX by_name")
    assert db.query_i64("PRAGMA schema_version") == 3
    assert db.rollback() && db.query_i64("PRAGMA schema_version") == 2
    assert db.query_i64("PRAGMA page_count") == db.to_bytes().len() / 4096
}

test "external schema changes refresh PRAGMA and report actual serialized root pages" {
    let tmp = fs.make_temp_dir("grace-schema-")
    assert tmp != ""
    defer { assert fs.remove_all(tmp) }
    let path = fs.path_join(tmp,"metadata.db")
    var owner = Sqlite.open(path)
    assert owner.exec("CREATE TABLE t(k INTEGER PRIMARY KEY, body BLOB); INSERT INTO t VALUES(1,zeroblob(16000))")
    var reader = Sqlite.open_readonly(path)
    assert owner.exec("CREATE TABLE second(id INTEGER PRIMARY KEY, label TEXT UNIQUE)")
    assert reader.query("PRAGMA table_info(second)").len() == 2
    assert reader.query_i64("PRAGMA page_count") == fs.file_size(path) / 4096
    let root = reader.query_i64("SELECT rootpage FROM sqlite_schema WHERE name='second'")
    assert root > 3
    assert fs.read_bytes(path)[(root-1)*4096] == 13
    assert reader.query_i64("PRAGMA schema_version") == 2
    assert reader.query("PRAGMA database_list").str(0,1) == "main"
    reader.close()
    owner.close()
}
