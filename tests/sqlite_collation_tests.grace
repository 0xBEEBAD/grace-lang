use std.crypto
use std.enc
use std.fs
use std.sqlite.{Sqlite}
use std.str
use std.sys

fn temp_db() -> str {
    fs.path_join(sys.temp_dir(), "grace-sqlite-coll-" + enc.hex_encode_bytes(crypto.random_bytes(16)) + ".db")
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

test "SQLite explicit collations BINARY, NOCASE and RTRIM in expressions, sorting, grouping and sets" {
    var db = Sqlite.open_memory()
    assert(!db.exec("CREATE TABLE bad(a TEXT COLLATE UNKNOWN)"), "unknown collation rejected")
    assert(!db.exec("SELECT 'a' COLLATE BOGUS"), "unknown expr collation rejected")

    assert(db.exec("CREATE TABLE t(
        id INTEGER PRIMARY KEY,
        nc TEXT COLLATE NOCASE,
        rt TEXT COLLATE RTRIM,
        bi TEXT COLLATE BINARY
    )"), "create table: " + db.last_error())
    assert(db.exec("INSERT INTO t VALUES
        (1, 'alpha', 'pad  ', 'alpha'),
        (2, 'ALPHA', 'pad',   'ALPHA'),
        (3, 'Beta',  'pad\t', 'Beta'),
        (4, 'gamma', 'end   ', 'gamma')
    "), "seed: " + db.last_error())

    // Comparisons, precedence (explicit > column > BINARY), CAST, NULLIF, MIN/MAX, CASE, BETWEEN, IN
    assert(db.query_i64("SELECT count(*) FROM t WHERE nc = 'ALPHA'") == 2, "column NOCASE eq")
    assert(db.query_i64("SELECT count(*) FROM t WHERE nc COLLATE BINARY = 'ALPHA'") == 1, "explicit BINARY overrides column NOCASE")
    assert(db.query_i64("SELECT count(*) FROM t WHERE bi = 'ALPHA' COLLATE NOCASE") == 2, "rhs explicit NOCASE overrides lhs column BINARY")
    assert(db.query_i64("SELECT count(*) FROM t WHERE rt = 'pad'") == 2, "RTRIM trims ASCII spaces only")
    assert(db.query_i64("SELECT count(*) FROM t WHERE rt = 'pad\t'") == 1, "RTRIM preserves tab")
    assert(db.query_i64("SELECT CAST(nc AS TEXT) = 'ALPHA' FROM t WHERE id = 1") == 1, "CAST preserves collation")
    assert(db.query_i64("SELECT NULLIF(nc, 'ALPHA') IS NULL FROM t WHERE id = 1") == 1, "NULLIF column NOCASE")
    assert(db.query_i64("SELECT NULLIF('ALPHA', nc) IS NULL FROM t WHERE id = 1") == 1, "NULLIF rhs column NOCASE")
    assert(db.query_str("SELECT min('Z', 'a' COLLATE NOCASE)") == "a", "scalar min explicit NOCASE")
    assert(db.query_str("SELECT max('Z', 'a' COLLATE NOCASE)") == "Z", "scalar max explicit NOCASE")
    assert(db.query_i64("SELECT CASE nc WHEN 'ALPHA' THEN 1 ELSE 0 END FROM t WHERE id = 1") == 1, "CASE column NOCASE")
    assert(db.query_i64("SELECT CASE 'ALPHA' WHEN nc THEN 1 ELSE 0 END FROM t WHERE id = 1") == 1, "CASE rhs column NOCASE")
    assert(db.query_i64("SELECT 'b' BETWEEN 'A' COLLATE NOCASE AND 'C'") == 0, "BETWEEN ignores RHS collation")
    assert(db.query_i64("SELECT ('b' COLLATE NOCASE) BETWEEN 'A' AND 'C'") == 1, "BETWEEN uses LHS collation")
    assert(db.query_i64("SELECT 'ALPHA' IN ('alpha' COLLATE NOCASE)") == 0, "IN list ignores RHS collation")
    assert(db.query_i64("SELECT ('ALPHA' COLLATE NOCASE) IN ('alpha')") == 1, "IN list uses LHS collation")
    assert(db.query_i64("SELECT 'ALPHA' IN (SELECT nc FROM t WHERE id = 1)") == 1, "IN subquery inherits column collation")
    assert(db.query_i64("SELECT ('ALPHA' COLLATE BINARY) IN (SELECT nc FROM t WHERE id = 1)") == 0, "IN subquery LHS explicit wins")

    // BLOB is ALWAYS byte-exact even under NOCASE / RTRIM
    assert(db.query_i64("SELECT X'6162' COLLATE NOCASE = X'4142'") == 0, "BLOB byte-exact under NOCASE")
    assert(db.query_i64("SELECT X'6120' COLLATE RTRIM = X'61'") == 0, "BLOB byte-exact under RTRIM")

    // ORDER BY, GROUP BY, DISTINCT, UNION, aggregates, windows, joins
    let ord = db.query("SELECT id FROM t ORDER BY nc ASC, id ASC")
    assert(ord.len() == 4 && ord.i64(0, 0) == 1 && ord.i64(1, 0) == 2 && ord.i64(2, 0) == 3 && ord.i64(3, 0) == 4, "ORDER BY column NOCASE")
    let ord_bin = db.query("SELECT id FROM t ORDER BY nc COLLATE BINARY ASC, id ASC")
    assert(ord_bin.i64(0, 0) == 2 && ord_bin.i64(1, 0) == 3 && ord_bin.i64(2, 0) == 1 && ord_bin.i64(3, 0) == 4, "ORDER BY explicit BINARY")

    let grp = db.query("SELECT count(*) FROM t GROUP BY nc")
    assert(grp.len() == 3, "GROUP BY NOCASE merges alpha/ALPHA")
    assert(db.query_i64("SELECT count(DISTINCT nc) FROM t") == 3, "COUNT(DISTINCT nc) NOCASE")
    assert(db.query_i64("SELECT count(DISTINCT rt) FROM t") == 3, "COUNT(DISTINCT rt) RTRIM")
    assert(db.query_str("SELECT min(bi COLLATE NOCASE) FROM t") == "alpha", "AGG MIN explicit NOCASE")
    assert(db.query_i64("SELECT count(*) FROM (SELECT DISTINCT nc FROM t)") == 3, "SELECT DISTINCT NOCASE")
    assert(db.query_i64("SELECT count(*) FROM (SELECT nc FROM t WHERE id = 1 UNION SELECT 'ALPHA')") == 1, "UNION NOCASE")
    assert(db.query_i64("SELECT count(*) FROM (SELECT 'ALPHA' UNION SELECT nc FROM t WHERE id = 1)") == 1, "UNION rhs NOCASE")

    // Window PARTITION BY / ORDER BY with NOCASE
    let win = db.query("SELECT id, count(*) OVER (PARTITION BY nc) FROM t ORDER BY id")
    assert(win.i64(0, 1) == 2 && win.i64(1, 1) == 2 && win.i64(2, 1) == 1, "window PARTITION BY NOCASE")

    // Joins with column collation and explicit COLLATE
    assert(db.exec("CREATE TABLE other(k TEXT COLLATE BINARY, v INT); INSERT INTO other VALUES('ALPHA', 10), ('beta', 20)"), "other")
    let j1 = db.query("SELECT t.id, other.v FROM t JOIN other ON t.nc = other.k ORDER BY t.id")
    assert(j1.len() == 3 && j1.i64(0, 0) == 1 && j1.i64(1, 0) == 2 && j1.i64(2, 0) == 3, "JOIN column NOCASE: " + str.from_i64(j1.len()))
}

test "SQLite collations on UNIQUE, PRIMARY KEY, composite indexes, UPSERT, FK and PRAGMA index_xinfo" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys = ON"), "fk on")
    assert(db.exec("CREATE TABLE users(
        id INTEGER PRIMARY KEY,
        email TEXT COLLATE NOCASE UNIQUE,
        code TEXT COLLATE BINARY
    )"), "users: " + db.last_error())
    assert(db.exec("CREATE UNIQUE INDEX idx_code_nc ON users(code COLLATE NOCASE)"), "idx_code_nc: " + db.last_error())
    assert(db.exec("CREATE INDEX idx_pair ON users(code COLLATE RTRIM, email COLLATE BINARY DESC)"), "idx_pair: " + db.last_error())

    // PRAGMA index_xinfo reports exact collations
    let xinfo = db.query("PRAGMA index_xinfo(idx_pair)")
    assert(xinfo.len() == 3, "index_xinfo len")
    assert(xinfo.str(0, 4) == "RTRIM" && xinfo.i64(0, 3) == 0, "idx_pair col 0 RTRIM")
    assert(xinfo.str(1, 4) == "BINARY" && xinfo.i64(1, 3) == 1, "idx_pair col 1 BINARY DESC")
    assert(xinfo.str(2, 4) == "BINARY" && xinfo.i64(2, 5) == 0, "idx_pair rowid key=0")

    // UNIQUE enforcement under NOCASE & BLOB distinct from TEXT
    assert(db.exec("INSERT INTO users VALUES(1, 'Alice@Ex.com', 'C1')"), "ins 1")
    assert(!db.exec("INSERT INTO users VALUES(2, 'alice@ex.com', 'C2')"), "unique NOCASE email conflict")
    assert(!db.exec("INSERT INTO users VALUES(2, 'bob@ex.com', 'c1')"), "unique NOCASE index conflict")
    assert(db.exec("INSERT INTO users VALUES(2, X'616C6963654065782E636F6D', X'6331')"), "BLOB does not collide with TEXT under NOCASE")

    // UPSERT target collation matching
    assert(!db.exec("INSERT INTO users VALUES(3, 'carol@ex.com', 'c1') ON CONFLICT(code) DO NOTHING"), "ON CONFLICT(code) misses NOCASE index")
    assert(db.exec("INSERT INTO users VALUES(3, 'carol@ex.com', 'c1') ON CONFLICT(code COLLATE NOCASE) DO UPDATE SET email = 'updated@ex.com'"), "ON CONFLICT(code COLLATE NOCASE) hits: " + db.last_error())
    assert(db.query_str("SELECT email FROM users WHERE id = 1") == "updated@ex.com", "upsert updated id=1")

    // Foreign key matches parent column collation and rejects mismatched parent unique index collation
    assert(db.exec("CREATE TABLE bad_p(x TEXT COLLATE NOCASE, UNIQUE(x COLLATE BINARY))"), "bad_p")
    assert(db.exec("CREATE TABLE bad_c(x TEXT REFERENCES bad_p(x))"), "bad_c")
    assert(db.exec("INSERT INTO bad_p VALUES('a')"), "seed bad_p")
    assert(!db.exec("INSERT INTO bad_c VALUES('a')"), "fk mismatch when parent index collation differs from column")

    assert(db.exec("CREATE TABLE p(k TEXT COLLATE NOCASE UNIQUE)"), "p")
    assert(db.exec("CREATE TABLE c(pk TEXT REFERENCES p(k) ON UPDATE CASCADE ON DELETE CASCADE)"), "c")
    assert(db.exec("INSERT INTO p VALUES('Hello'); INSERT INTO c VALUES('hello')"), "fk child matches parent via parent NOCASE: " + db.last_error())
    assert(db.exec("UPDATE p SET k = 'HELLO' WHERE k = 'hello'"), "case-only update keeps key equal")
    assert(db.query_str("SELECT pk FROM c") == "hello", "no spurious cascade on case-only update")
    assert(db.exec("UPDATE p SET k = 'World' WHERE k = 'hello'"), "real update cascades: " + db.last_error())
    assert(db.query_str("SELECT pk FROM c") == "World", "cascade updated child")
    assert(db.exec("DELETE FROM p WHERE k = 'world'"), "delete cascades: " + db.last_error())
    assert(db.query_i64("SELECT count(*) FROM c") == 0, "cascade deleted child")

    let ic = db.query("PRAGMA integrity_check")
    assert(ic.len() == 1 && ic.str(0, 0) == "ok", "integrity_check ok: " + ic.str(0, 0))
}

test "SQLite collations bidirectional file interoperability with sqlite3 CLI" {
    if str.len(sys.find_in_path("sqlite3")) > 0 {
        let p1 = temp_db()
        defer { let _ = fs.remove(p1) }
        // Grace writes -> sqlite3 reads & checks integrity
        var db = Sqlite.open(p1)
        assert(db.is_valid(), db.last_error())
        assert(db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, a TEXT COLLATE NOCASE UNIQUE, b TEXT COLLATE RTRIM)"), "create: " + db.last_error())
        assert(db.exec("CREATE INDEX ib ON t(b COLLATE RTRIM DESC, a COLLATE NOCASE ASC)"), "idx: " + db.last_error())
        assert(db.exec("INSERT INTO t VALUES(1, 'Beta', 'x  '), (2, 'alpha', 'y'), (3, 'GAMMA', 'z ')"), "insert: " + db.last_error())
        db.close()

        assert(run_sqlite(p1, "PRAGMA integrity_check;") == "ok", "sqlite3 integrity_check on Grace DB")
        assert(run_sqlite(p1, "SELECT group_concat(id, ',') FROM (SELECT id FROM t ORDER BY a);") == "2,1,3", "sqlite3 reads NOCASE index order")

        // sqlite3 writes -> Grace opens, verifies & queries
        let _ = run_sqlite(p1, "INSERT INTO t VALUES(4, 'delta', 'w   ');")
        var db2 = Sqlite.open(p1)
        assert(db2.is_valid(), "Grace opens sqlite3-updated collated DB: " + db2.last_error())
        let ic2 = db2.query("PRAGMA integrity_check")
        assert(ic2.len() == 1 && ic2.str(0, 0) == "ok", "Grace integrity_check ok")
        assert(db2.query_i64("SELECT id FROM t WHERE a = 'DELTA'") == 4, "Grace queries sqlite3 row via NOCASE")
        assert(db2.query_i64("SELECT id FROM t WHERE b = 'w'") == 4, "Grace queries sqlite3 row via RTRIM")
        db2.close()
    }
}
