use std.fs
use std.sqlite.{Sqlite}
use std.str
use std.sys

fn index_cli(path: str, sql: str) -> str {
    var args = StrVec.new()
    args.push(sys.find_in_path("sqlite3"))
    args.push(path)
    args.push(sql)
    let status = sys.exec_capture(args)
    assert(status == 0, sys.last_stderr())
    str.trim(sys.last_stdout())
}

test "SQLite index metadata records every key, direction and auxiliary rowid" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE mixed(id INTEGER PRIMARY KEY, a INT, b TEXT, c BLOB);
        CREATE INDEX by_tuple ON mixed(a DESC,b ASC,c DESC);
        CREATE INDEX by_alias ON mixed(id DESC);
        INSERT INTO mixed VALUES(7,3,'x',X'0002'),(6,3,'x',X'0001'),(-9,3,'x',X'0002'),
            (5,3,'z',NULL),(4,3,NULL,X'01'),(2,2,'x',X'ff'),(-1,NULL,'aa',NULL),(11,3,'x',NULL)"), db.last_error())
    let info = db.query("PRAGMA index_info(by_tuple)")
    assert(info.len() == 3 && info.col_count() == 3 && info.str(2,2) == "c", "key columns only")
    let xinfo = db.query("PRAGMA index_xinfo(by_tuple)")
    assert(xinfo.len() == 4 && xinfo.col_count() == 6, "extended layout")
    for k in 0..3 {
        assert(xinfo.i64(k,0) == k && xinfo.i64(k,1) == k + 1, "column ordinal")
        assert(xinfo.i64(k,3) == 1 - (k % 2) && xinfo.str(k,4) == "BINARY" && xinfo.i64(k,5) == 1, "direction, collation and key")
    }
    assert(xinfo.i64(3,0) == 3 && xinfo.i64(3,1) == -1 && xinfo.is_null(3,2) && xinfo.i64(3,3) == 0 && xinfo.i64(3,5) == 0, "ascending rowid suffix")
    let alias = db.query("PRAGMA index_xinfo(by_alias)")
    assert(alias.len() == 2 && alias.i64(0,1) == 0 && alias.i64(0,3) == 1 && alias.i64(1,1) == -1, "rowid alias still has a suffix")
    let image = db.to_bytes()
    var loaded = Sqlite.from_bytes(image)
    assert(loaded.is_valid() && loaded.query_str("PRAGMA integrity_check") == "ok", loaded.last_error())
    assert(loaded.query_json("PRAGMA index_xinfo(by_tuple)") == xinfo.to_json(), "metadata survives reloading")
    if sys.find_in_path("sqlite3") != "" {
        let dir = fs.make_temp_dir("grace-index-direction-")
        assert dir != ""
        defer { assert fs.remove_all(dir) }
        let path = fs.path_join(dir,"index.db")
        assert fs.write_bytes(path, image)
        let result = index_cli(path, "PRAGMA integrity_check;
            SELECT group_concat(id, ',') FROM (SELECT id FROM mixed INDEXED BY by_tuple ORDER BY a DESC,b,c DESC,rowid);
            SELECT group_concat(id, ',') FROM (SELECT id FROM mixed INDEXED BY by_alias ORDER BY id DESC)")
        assert(result == "ok\n4,-9,7,6,11,5,2,-1\n11,7,6,5,4,2,-1,-9", "SQLite verifies mixed order, embedded zeros and rowid ties: " + result)
    }
}

test "SQLite distinguishes composite PRIMARY KEY and UNIQUE origins sharing a first column" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE k(a TEXT,b INTEGER,c TEXT,PRIMARY KEY(a DESC,b),UNIQUE(a,c DESC));
        INSERT INTO k VALUES('x',3,NULL),('x',1,NULL),('x',2,'a'),('y',2,'a'),(NULL,2,'a'),(NULL,2,'a')"), db.last_error())
    let list = db.query("PRAGMA index_list(k)")
    assert(list.len() == 2 && list.str(0,3) == "u" && list.str(1,3) == "pk", "constraint origin belongs to whole key")
    let pk = db.query("PRAGMA index_xinfo(sqlite_autoindex_k_1)")
    assert(pk.len() == 3 && pk.i64(0,3) == 1 && pk.i64(1,3) == 0, "primary key direction")
    var loaded = Sqlite.from_bytes(db.to_bytes())
    assert(loaded.is_valid() && loaded.row_count("k") == 6, "duplicate NULL tuples are valid")
    assert(!loaded.exec("INSERT INTO k VALUES('x',3,'free')") && !loaded.exec("INSERT INTO k VALUES('x',6,'a')"), "both composite constraints restored")
    assert(loaded.exec("ALTER TABLE k RENAME TO pairs; ALTER TABLE pairs RENAME COLUMN c TO third"), loaded.last_error())
    let renamed = loaded.query("PRAGMA index_info(sqlite_autoindex_pairs_2)")
    assert(renamed.len() == 2 && renamed.str(1,2) == "third", "autoindex rename preserves key positions")
    let bytes = loaded.to_bytes()
    var again = Sqlite.from_bytes(bytes)
    assert(again.is_valid() && again.query_str("PRAGMA integrity_check") == "ok", "renamed composite autoindexes reload")
    let origins = again.query("PRAGMA index_list(pairs)")
    assert(origins.str(0,3) == "u" && origins.str(1,3) == "pk", "renamed overlapping origins")
    if sys.find_in_path("sqlite3") != "" {
        let dir = fs.make_temp_dir("grace-index-origins-")
        assert dir != ""
        defer { assert fs.remove_all(dir) }
        let path = fs.path_join(dir, "origins.db")
        assert fs.write_bytes(path, bytes)
        let result = index_cli(path, "PRAGMA integrity_check; PRAGMA index_list(pairs); PRAGMA index_info(sqlite_autoindex_pairs_2)")
        assert(result == "ok\n0|sqlite_autoindex_pairs_2|1|u|0\n1|sqlite_autoindex_pairs_1|1|pk|0\n0|0|a\n1|2|third", "SQLite interprets both renamed keys: " + result)
    }
}

test "SQLite verifies trailing fields, per-key order, rowid ties and duplicate locators on load" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(a INT,b INT); INSERT INTO t VALUES(11,16),(11,17),(11,17); CREATE INDEX pair ON t(a,b DESC)"), db.last_error())
    let image = db.to_bytes()
    assert(Sqlite.from_bytes(image).is_valid(), "valid image")
    let root = db.query_i64("SELECT rootpage FROM sqlite_schema WHERE name='pair'")
    let base = (root - 1) * 4096
    assert(root > 1 && image[base] == 10 && image.read_u16_be(base + 3) == 3, "leaf fixture")
    let first = image.read_u16_be(base + 8)
    let second = image.read_u16_be(base + 10)
    let last = image.read_u16_be(base + 12)
    let cell = base + first
    assert(image[cell + 1] == 4 && image[cell + 5] == 11 && image[cell + 6] == 17 && image[cell + 7] == 2, "fixed integer record layout")
    var bad = image.slice_copy(0, image.len())
    bad[cell + 6] = 16
    assert(!Sqlite.from_bytes(bad).is_valid(), "wrong second component for a valid rowid")
    bad = image.slice_copy(0, image.len())
    bad.write_u16_be(base + 8, second); bad.write_u16_be(base + 10, first)
    assert(!Sqlite.from_bytes(bad).is_valid(), "equal tuples must have ascending rowids")
    bad = image.slice_copy(0, image.len())
    bad.write_u16_be(base + 8, last); bad.write_u16_be(base + 12, first)
    assert(!Sqlite.from_bytes(bad).is_valid(), "violated descending second key")
    bad = image.slice_copy(0, image.len())
    bad[cell + 7] = 3
    assert(!Sqlite.from_bytes(bad).is_valid(), "duplicate rowid cannot hide a missing index entry")
}

test "SQLite indexes span PAX blocks and carry multi-byte record headers" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE data(id INTEGER PRIMARY KEY, a INT, b TEXT, c REAL); BEGIN")
    var ins = db.prepare("INSERT INTO data VALUES(?,?,?,?)")
    for i in 0..4200 {
        assert(ins.reset().arg_i64(i + 1).arg_i64((i * 13) % 31).arg_str(str.from_i64(i % 11)).arg_f64((i % 5) as f64).exec() == 1, db.last_error())
    }
    assert(db.exec("COMMIT; DELETE FROM data WHERE id=4096; CREATE INDEX multi ON data(a DESC,b,c DESC);
        CREATE INDEX reversed ON data(id DESC); CREATE INDEX already_ordered ON data(id)"), db.last_error())
    var cols = StringBuilder.with_capacity(2000)
    var keys = StringBuilder.with_capacity(2000)
    var vals = StringBuilder.with_capacity(400)
    for i in 0..132 {
        if i > 0 { cols.push_byte(44); keys.push_byte(44); vals.push_byte(44) }
        let name = "k" + str.from_i64(i)
        cols.push_str(name + " INT")
        keys.push_str(name + (if i % 2 == 1 { " DESC" } else { " ASC" }))
        vals.push_str("1")
    }
    assert(db.exec("CREATE TABLE wide(" + cols.finish() + "); CREATE INDEX longkey ON wide(" + keys.finish() + "); INSERT INTO wide VALUES(" + vals.finish() + ")"), db.last_error())
    let image = db.to_bytes()
    var again = Sqlite.from_bytes(image)
    assert(again.is_valid() && again.row_count("data") == 4199 && again.query("PRAGMA index_xinfo(longkey)").len() == 133, again.last_error())
    if sys.find_in_path("sqlite3") != "" {
        let dir = fs.make_temp_dir("grace-index-wide-")
        assert dir != ""
        defer { assert fs.remove_all(dir) }
        let path = fs.path_join(dir,"wide.db")
        assert fs.write_bytes(path, image)
        assert(index_cli(path, "PRAGMA integrity_check; SELECT count(*) FROM data INDEXED BY multi; SELECT count(*) FROM wide INDEXED BY longkey") == "ok\n4199\n1", "SQLite reads multi-page mixed index and wide record")
    }
}

test "SQLite CLI exchanges interior and overflow composite index keys with Grace" {
    if sys.find_in_path("sqlite3") == "" { return }
    let dir = fs.make_temp_dir("grace-index-overflow-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir,"overflow.db")
    let report = "PRAGMA integrity_check; SELECT group_concat(id,',') FROM (SELECT id FROM docs INDEXED BY mixed ORDER BY category DESC,title,payload DESC,id)"
    let original = index_cli(path, "PRAGMA page_size=512;
        CREATE TABLE docs(id INTEGER PRIMARY KEY,category INT,title TEXT,payload BLOB);
        CREATE INDEX mixed ON docs(category DESC,title,payload DESC);
        WITH RECURSIVE numbers(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM numbers WHERE i<260)
        INSERT INTO docs SELECT i,(i*7)%3,printf('value%d',i%4),zeroblob(5100+(i*151)%560) FROM numbers;
        " + report)
    var db = Sqlite.open(path)
    assert(db.is_valid() && db.row_count("docs") == 260, db.last_error())
    assert(db.exec("CREATE INDEX descending ON docs(title DESC,category DESC); PRAGMA user_version=8"), db.last_error())
    db.close()
    let actual = index_cli(path, report)
    assert(actual == original, "SQLite validates promoted composite keys and overflow chains after rewrite")
    let _ = index_cli(path, "UPDATE docs SET payload=X'0000ff' WHERE id=4; DELETE FROM docs WHERE id=2")
    var re = Sqlite.open(path)
    assert(re.is_valid() && re.row_count("docs") == 259, re.last_error())
    assert(re.exec("UPDATE docs SET title='after' WHERE id=9"), re.last_error())
    re.close()
    assert(index_cli(path, "PRAGMA integrity_check; SELECT title FROM docs INDEXED BY descending WHERE id=9") == "ok\nafter", "secondary component update persisted")
}
