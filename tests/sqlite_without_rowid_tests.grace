use std.crypto
use std.enc
use std.fs
use std.sqlite.{Sqlite}
use std.str
use std.sys

fn temp_db() -> str {
    fs.path_join(sys.temp_dir(), "grace-sqlite-wr-" + enc.hex_encode_bytes(crypto.random_bytes(16)) + ".db")
}

fn run_sqlite(path: str, sql: str) -> str {
    var argv = StrVec.new()
    argv.push(sys.find_in_path("sqlite3"))
    argv.push(path)
    argv.push(sql)
    let status = sys.exec_capture(argv)
    assert(status == 0, "SQLite CLI: " + sys.last_stderr())
    str.trim(sys.last_stdout())
}

test "SQLite WITHOUT ROWID validation, constraints, STRICT, metadata and implicit rowid rejection" {
    var db = Sqlite.open_memory()
    assert(!db.exec("CREATE TABLE bad1(a INT) WITHOUT ROWID"), "WITHOUT ROWID requires PK")
    assert(!db.exec("CREATE TABLE bad2(a INTEGER PRIMARY KEY AUTOINCREMENT) WITHOUT ROWID"), "AUTOINCREMENT forbidden on WITHOUT ROWID")
    assert(!db.exec("CREATE TABLE bad3(a INT PRIMARY KEY, CHECK(rowid > 0)) WITHOUT ROWID"), "implicit rowid forbidden in CHECK")

    assert(db.exec("CREATE TABLE kv(k TEXT COLLATE NOCASE PRIMARY KEY, v INT) WITHOUT ROWID, STRICT"), "create WITHOUT ROWID STRICT: " + db.last_error())
    assert(db.exec("CREATE TABLE kv2(id INTEGER PRIMARY KEY, val TEXT) STRICT, WITHOUT ROWID"), "create STRICT WITHOUT ROWID: " + db.last_error())

    // PK is implicitly NOT NULL even for INTEGER PRIMARY KEY on WITHOUT ROWID
    assert(!db.exec("INSERT INTO kv2 VALUES(NULL, 'a')"), "INTEGER PRIMARY KEY rejects NULL on WITHOUT ROWID")
    assert(db.exec("INSERT INTO kv2 VALUES(1, 'a'), (2, 'b')"), "insert kv2")
    assert(!db.exec("SELECT rowid FROM kv2"), "implicit rowid rejected on WITHOUT ROWID")

    // STRICT + NOCASE PK works
    assert(db.exec("INSERT INTO kv VALUES('Alpha', 10), ('Beta', 20)"), "insert kv")
    assert(!db.exec("INSERT INTO kv VALUES('alpha', 30)"), "NOCASE PK conflict on WITHOUT ROWID")
    assert(!db.exec("INSERT INTO kv VALUES('Gamma', 'not_int')"), "STRICT enforced on WITHOUT ROWID")
    assert(db.exec("INSERT INTO kv VALUES('alpha', 99) ON CONFLICT(k) DO UPDATE SET v = EXCLUDED.v"), "UPSERT on WITHOUT ROWID: " + db.last_error())
    assert(db.query_i64("SELECT v FROM kv WHERE k = 'ALPHA'") == 99, "UPSERT updated value")

    // Composite PK with DESC + secondary indexes + PRAGMA index_xinfo
    assert(db.exec("CREATE TABLE t(v TEXT, b TEXT COLLATE NOCASE, a INT, PRIMARY KEY(a DESC, b)) WITHOUT ROWID"), "composite WITHOUT ROWID")
    assert(db.exec("CREATE INDEX ix_v ON t(v)"), "ix_v")
    assert(db.exec("CREATE INDEX ix_bv ON t(b, v)"), "ix_bv")
    assert(db.exec("CREATE INDEX ix_bin ON t(b COLLATE BINARY)"), "ix_bin")

    let xpk = db.query("PRAGMA index_xinfo(sqlite_autoindex_t_1)")
    assert(xpk.len() == 3, "pk xinfo len")
    assert(xpk.str(0, 2) == "a" && xpk.i64(0, 3) == 1 && xpk.i64(0, 5) == 1, "pk col 0 a DESC key=1")
    assert(xpk.str(1, 2) == "b" && xpk.str(1, 4) == "NOCASE" && xpk.i64(1, 5) == 1, "pk col 1 b NOCASE key=1")
    assert(xpk.str(2, 2) == "v" && xpk.i64(2, 5) == 0, "pk non-key col v key=0")

    let xb = db.query("PRAGMA index_xinfo(ix_bv)")
    assert(xb.len() == 3 && xb.str(0, 2) == "b" && xb.str(1, 2) == "v" && xb.str(2, 2) == "a" && xb.i64(2, 5) == 0, "ix_bv omits duplicate b, appends a")

    let xbin = db.query("PRAGMA index_xinfo(ix_bin)")
    assert(xbin.len() == 3 && xbin.str(0, 2) == "b" && xbin.str(0, 4) == "BINARY" && xbin.str(1, 2) == "a" && xbin.str(2, 2) == "b" && xbin.str(2, 4) == "NOCASE", "ix_bin keeps b NOCASE suffix because coll differs")
}

test "SQLite WITHOUT ROWID bidirectional file interoperability with sqlite3 CLI" {
    if str.len(sys.find_in_path("sqlite3")) > 0 {
        let p = temp_db()
        defer { let _ = fs.remove(p) }
        var db = Sqlite.open(p)
        assert(db.is_valid(), db.last_error())
        assert(db.exec("CREATE TABLE items(val TEXT, b TEXT COLLATE NOCASE, a INT, u TEXT UNIQUE, PRIMARY KEY(a DESC, b)) WITHOUT ROWID"), "create: " + db.last_error())
        assert(db.exec("CREATE INDEX idx_val ON items(val)"), "idx_val")
        assert(db.exec("CREATE INDEX idx_b_bin ON items(b COLLATE BINARY)"), "idx_b_bin")
        assert(db.exec("CREATE UNIQUE INDEX idx_part ON items(lower(val)) WHERE a > 5"), "idx_part")
        // Insert enough rows to create multi-page interior B-trees too
        assert(db.begin(), "begin")
        for i in 1..150 {
            let s = "v_" + str.from_i64(i)
            let b = "key_" + str.from_i64(i % 25) + "_" + str.from_i64(i)
            let u = "uniq_" + str.from_i64(i)
            assert(db.exec("INSERT INTO items VALUES('" + s + "', '" + b + "', " + str.from_i64(i % 10) + ", '" + u + "')"), "ins: " + db.last_error())
        }
        assert(db.commit(), "commit: " + db.last_error())
        db.close()

        assert(run_sqlite(p, "PRAGMA integrity_check;") == "ok", "sqlite3 integrity_check on Grace WITHOUT ROWID DB")
        assert(run_sqlite(p, "SELECT count(*) FROM items;") == "149", "sqlite3 row count")
        let _ = run_sqlite(p, "INSERT INTO items VALUES('from_cli', 'CLI_Key', 7, 'uniq_cli'); DELETE FROM items WHERE u = 'uniq_1';")

        var db2 = Sqlite.open(p)
        assert(db2.is_valid(), "Grace opens sqlite3-modified WITHOUT ROWID DB: " + db2.last_error())
        assert(db2.query_i64("SELECT count(*) FROM items") == 149, "Grace sees updated row count")
        assert(db2.query_str("SELECT val FROM items WHERE a = 7 AND b = 'cli_key'") == "from_cli", "Grace reads sqlite3 WITHOUT ROWID row via NOCASE PK")
        let ic = db2.query("PRAGMA integrity_check")
        assert(ic.len() == 1 && ic.str(0, 0) == "ok", "Grace integrity_check ok")
        db2.close()
    }
}
