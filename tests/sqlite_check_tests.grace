use std.crypto
use std.enc
use std.fs
use std.sqlite
use std.sqlite.{Sqlite}
use std.str
use std.sys

fn check_path() -> str {
    fs.path_join(sys.temp_dir(), "grace-sqlite-check-" + enc.hex_encode_bytes(crypto.random_bytes(16)) + ".db")
}

fn sqlite_cli(path: str, sql: str) -> str {
    var argv = StrVec.new()
    argv.push(sys.find_in_path("sqlite3"))
    argv.push(path)
    argv.push(sql)
    let status = sys.exec_capture(argv)
    assert(status == 0, "SQLite CLI: " + sys.last_stderr())
    str.trim(sys.last_stdout())
}

test "SQLite binds named and unnamed CHECK expressions to complete candidate rows" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE spans(
        id INTEGER PRIMARY KEY AUTOINCREMENT CHECK (id > 0),
        low INT CONSTRAINT nonnegative CHECK(low >= 0) CHECK (low < high),
        high INT, name TEXT CHECK(length(trim(name)) BETWEEN 1 AND 8),
        CONSTRAINT bounds CHECK(high <= 100 AND (low IS NULL OR high IS NOT NULL)),
        UNIQUE(name)) STRICT"), db.last_error())
    var ins = db.prepare("INSERT INTO spans(low,high,name) VALUES(?,?,?)")
    assert(ins.arg_i64(1).arg_i64(3).arg_str("a").exec() == 1, db.last_error())
    assert(ins.reset().arg_i64(-1).arg_i64(2).arg_str("b").exec() == -1, "prepared fast insert")
    assert(db.last_code() == sqlite.SQLITE_CONSTRAINT && db.last_error() == "CHECK constraint failed: nonnegative", "constraint label")
    assert(ins.reset().arg_i64(4).arg_i64(4).arg_str("c").exec() == -1 && str.contains(db.last_error(), "low < high"), "unnamed expression")
    assert(ins.reset().arg_i64(4).arg_i64(5).arg_str("  ").exec() == -1, "nested scalar functions")
    assert(!db.exec("INSERT INTO spans VALUES(-9,2,3,'d')"), "explicit rowid checked")
    assert(!db.exec("INSERT INTO spans(low,high) VALUES(1,101)") && str.contains(db.last_error(), "bounds"), "table check")
    assert(db.exec("INSERT INTO spans(name) VALUES('ok')") && db.last_insert_rowid() == 2, "NULL satisfies unknown and failed inserts do not advance ids")
    assert(!db.exec("INSERT INTO spans(low) VALUES(1)"), "IS NOT NULL fails despite other unknown terms")
    assert(db.row_count("spans") == 2 && db.query_i64("SELECT seq FROM sqlite_sequence") == 2, "no partial writes")
}

test "SQLite CHECK uses three-valued SQL logic and declared numeric affinity" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(x INTEGER CHECK(x >= 0), y REAL, z TEXT CHECK(z IN ('a','b')), CHECK(y BETWEEN x AND 10))"), db.last_error())
    assert(db.exec("INSERT INTO t VALUES(NULL,4,NULL),(3,NULL,'a'),(NULL,NULL,'b')"), "unknown CHECK accepted")
    assert(!db.exec("INSERT INTO t VALUES(NULL,11,'a')"), "unknown AND false fails")
    assert(!db.exec("INSERT INTO t VALUES(2,1,NULL)"), "false comparison")
    assert(!db.exec("INSERT INTO t VALUES('-2',0,NULL)"), "negative numeric text converted before checking")
    assert(!db.exec("INSERT INTO t VALUES('-2.5',0,NULL)"), "fractional numeric text converted")
    assert(!db.exec("INSERT INTO t VALUES(NULL,NULL,'c')"), "IN false")
    assert(db.exec("CREATE TABLE truth(x CHECK(x)); INSERT INTO truth VALUES(NULL),(2),(-1.5),('2')"), db.last_error())
    assert(!db.exec("INSERT INTO truth VALUES(0)") && !db.exec("INSERT INTO truth VALUES('false')"), "numeric zero fails")
    assert(db.exec("CREATE TABLE rem(x INT CHECK(x%2=0), CHECK(NULL OR 0), CHECK(2/0))"), db.last_error())
    assert(db.exec("INSERT INTO rem VALUES(4)") && !db.exec("INSERT INTO rem VALUES(3)"), "arithmetic and NULL")
    assert(db.exec("CREATE TABLE never(x CHECK(x IN ()))") && !db.exec("INSERT INTO never VALUES(NULL)"), "empty IN is false")
}

test "SQLite CHECK rejects invalid point updates and validates combined assignments before mutation" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE ranges(id INTEGER PRIMARY KEY, a INT, b INT, code TEXT UNIQUE, CHECK(a<b), CHECK(id>0), CHECK(length(code)>0));
        INSERT INTO ranges VALUES(1,2,5,'a'),(2,7,9,'b')"), db.last_error())
    var update = db.prepare("UPDATE ranges SET a=? WHERE id=?")
    assert(update.arg_i64(5).arg_i64(1).exec() == -1 && db.last_code() == sqlite.SQLITE_CONSTRAINT, "prepared point update")
    assert(db.exec("UPDATE ranges SET a=6,b=8 WHERE id=1"), "check sees complete assignment")
    assert(!db.exec("UPDATE ranges SET id=-2 WHERE id=1"), "updated rowid")
    assert(!db.exec("UPDATE ranges SET b=7,code=code || 'x'"), "later failure rolls back earlier row")
    assert(db.query_i64("SELECT b FROM ranges WHERE code='a'") == 8 && db.query_i64("SELECT b FROM ranges WHERE code='b'") == 9, "statement rollback restores indexed row")
    assert(db.exec("UPDATE OR IGNORE ranges SET b=7"), "skip only invalid row")
    assert(db.query_i64("SELECT b FROM ranges WHERE id=1") == 7 && db.query_i64("SELECT b FROM ranges WHERE id=2") == 9, "partial ignore")
    assert(db.exec("UPDATE OR IGNORE ranges SET a=10 WHERE id=1") && db.changes() == 0, "point update ignore")
    assert(!db.exec("UPDATE OR REPLACE ranges SET a=20,code='b' WHERE id=1") && db.row_count("ranges") == 2, "check before REPLACE deletions")
    assert(!db.exec("INSERT OR REPLACE INTO ranges VALUES(1,15,2,'b')") && db.row_count("ranges") == 2, "failed replace leaves both originals")
    assert(db.query_str("PRAGMA integrity_check") == "ok", db.last_error())
}

test "SQLite enforces CHECK on ignored inserts and both sides of UPSERT" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY AUTOINCREMENT, k TEXT UNIQUE, a INTEGER, b INTEGER, CHECK(a < b));
        INSERT INTO t(k,a,b) VALUES('k',1,3)"), db.last_error())
    assert(db.exec("INSERT OR IGNORE INTO t(k,a,b) VALUES('bad',4,1)") && db.changes() == 0, "ignore skips row")
    assert(db.query_i64("SELECT seq FROM sqlite_sequence") == 2, "ignored insert consumes id")
    assert(!db.exec("INSERT INTO t(k,a,b) VALUES('k',8,4) ON CONFLICT(k) DO NOTHING"), "DO NOTHING only handles uniqueness")
    assert(!db.exec("INSERT INTO t(k,a,b) VALUES('k',9,2) ON CONFLICT(k) DO UPDATE SET a=1"), "insert-side check")
    assert(!db.exec("INSERT INTO t(k,a,b) VALUES('k',6,8) ON CONFLICT(k) DO UPDATE SET a=excluded.a"), "update-side check")
    assert(db.query_i64("SELECT seq FROM sqlite_sequence") == 2 && db.query_i64("SELECT a FROM t") == 1, "failed UPSERT has no side effects")
    assert(db.exec("INSERT INTO t(k,a,b) VALUES('k',6,8) ON CONFLICT(k) DO UPDATE SET a=excluded.a,b=excluded.b"), db.last_error())
    assert(db.query_i64("SELECT a+b FROM t") == 14 && db.query_i64("SELECT seq FROM sqlite_sequence") == 3, "combined UPSERT")
}

test "SQLite validates ALTER CHECK against old rows and restores old programs on rollback" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, n INT, CHECK(n>0)); INSERT INTO t VALUES(1,2),(2,7)"), db.last_error())
    assert(!db.exec("ALTER TABLE t ADD COLUMN cap INT DEFAULT 5 CHECK(n<cap)"), "invalid existing row rejects new definition")
    assert(db.query("PRAGMA table_info(t)").len() == 2 && db.query_i64("SELECT SUM(n) FROM t") == 9, "failed ALTER restores schema and blocks")
    assert(!db.exec("ALTER TABLE t ADD COLUMN bad INT CHECK(missing>0)"), "unknown column rejected")
    assert(db.exec("BEGIN; SAVEPOINT s; ALTER TABLE t ADD COLUMN cap INT DEFAULT 10 CONSTRAINT fits CHECK(n<cap)"), db.last_error())
    assert(!db.exec("UPDATE t SET n=11 WHERE id=2") && str.contains(db.last_error(), "fits"), "new check active")
    assert(db.exec("ROLLBACK TO s; RELEASE s; COMMIT"), db.last_error())
    assert(db.exec("UPDATE t SET n=11 WHERE id=2") && !db.exec("UPDATE t SET n=0 WHERE id=2"), "rollback restores old program")
    assert(db.exec("ALTER TABLE t ADD COLUMN cap INT DEFAULT 15 CHECK(n<cap); ALTER TABLE t ADD COLUMN extra TEXT"), db.last_error())
    var image = Sqlite.from_bytes(db.to_bytes())
    assert(image.is_valid(), image.last_error())
    assert(!image.exec("UPDATE t SET cap=1 WHERE id=2") && !image.exec("INSERT INTO t(n) VALUES(0)"), "both constraints restored")
    assert(image.exec("INSERT INTO t(n) VALUES(3)"), image.last_error())
}

test "SQLite CHECK rejects unknown columns, parameters, subqueries and nondeterministic expressions" {
    var db = Sqlite.open_memory()
    assert(!db.exec("CREATE TABLE bad(x CHECK(nonexistent > 0))"), "unknown column")
    assert(!db.exec("CREATE TABLE bad(x CHECK(other.x > 0))"), "unknown qualifier")
    assert(!db.exec("CREATE TABLE bad(x CHECK(x > ?))"), "unbound parameter")
    assert(!db.exec("CREATE TABLE bad(x CHECK(x IN (SELECT 1)))"), "subquery")
    assert(!db.exec("CREATE TABLE bad(x CHECK(SUM(x)>0))"), "aggregate")
    assert(!db.exec("CREATE TABLE bad(x CHECK(x>0 OR random()>0))"), "nondeterminism in branch")
    assert(!db.exec("CREATE TABLE bad(x CHECK(last_insert_rowid()>0))"), "connection dependent function")
    assert(!db.exec("CREATE TABLE bad(x CHECK())") && !db.has_table("bad"), "malformed CHECK")
    assert(!db.exec("CREATE TABLE bad(x REFERENCES t(x,x) MATCH FULL CHECK(x > 0))"), "unsupported foreign key")
    assert(db.exec("CREATE TABLE good(x TEXT CHECK(length(good.x)>0))") && !db.exec("INSERT INTO good VALUES('')"), "qualified name")
}

test "SQLite exchanges CHECK declarations and guarded writes with the CLI" {
    if str.len(sys.find_in_path("sqlite3")) > 0 {
        let path = check_path()
        let _ = sqlite_cli(path, "CREATE TABLE ledger(id INTEGER PRIMARY KEY AUTOINCREMENT, paid INT CONSTRAINT positive CHECK(paid >= 0), total INT, CONSTRAINT ceiling CHECK(paid <= total)) STRICT;
            INSERT INTO ledger(paid,total) VALUES(3,10); ALTER TABLE ledger ADD COLUMN due INT DEFAULT 10 CHECK(due >= paid)")
        var db = Sqlite.open(path)
        assert(db.is_valid(), db.last_error())
        let original = fs.read_bytes(path)
        assert(!db.exec("UPDATE ledger SET paid=11 WHERE id=1") && !db.exec("INSERT INTO ledger(paid,total) VALUES(-1,3)"), "SQLite constraints enforced in Grace")
        assert(fs.read_bytes(path).eq(original), "failed statements leave file untouched")
        assert(db.exec("CREATE TABLE plans(x INT CHECK(x>0), code TEXT, CONSTRAINT valid CHECK(length(code) > 1)); INSERT INTO plans VALUES(3,'ab')"), db.last_error())
        assert(db.exec("ALTER TABLE ledger ADD COLUMN label TEXT CHECK(length(label) < 5); INSERT INTO ledger(paid,total,label) VALUES(4,5,'ok')"), db.last_error())
        db.close()
        let result = sqlite_cli(path, "PRAGMA integrity_check; INSERT OR IGNORE INTO plans VALUES(-2,'zz'); UPDATE OR IGNORE plans SET code='a';
            INSERT OR IGNORE INTO ledger(paid,total,label) VALUES(4,8,'too long'); SELECT count(*),sum(paid) FROM ledger; SELECT x,code FROM plans")
        assert(result == "ok\n2|7\n3|ab", "SQLite enforces persisted checks: " + result)
        assert(fs.remove(path), "remove fixture")
        let invalid = check_path()
        let _ = sqlite_cli(invalid, "CREATE TABLE broken(x CHECK(x > 0)); PRAGMA ignore_check_constraints=ON; INSERT INTO broken VALUES(-1)")
        let snapshot = fs.read_bytes(invalid)
        var rejected = Sqlite.open(invalid)
        assert(!rejected.is_valid() && !rejected.exec("DELETE FROM broken"), "inconsistent stored CHECK fails closed")
        rejected.close()
        assert(fs.read_bytes(invalid).eq(snapshot) && fs.remove(invalid), "preserve inconsistent file")
    }
}

test "SQLite CHECK comparisons apply numeric and text affinity" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(n INT CHECK(n BETWEEN '1' AND '12') CHECK(n IN ('2','10')), code TEXT CHECK(code = 42),
        CHECK('0' < n AND n < code))"), db.last_error())
    assert(db.exec("INSERT INTO t VALUES(10,'42'),('2',42)"), db.last_error())
    assert(!db.exec("INSERT INTO t VALUES(11,42)") && !db.exec("INSERT INTO t VALUES(2,43)"), "list and text comparison")
    assert(db.exec("CREATE TABLE mixed(n INTEGER, t TEXT, CHECK(n < t))"), db.last_error())
    assert(db.exec("INSERT INTO mixed VALUES(1,'10')") && !db.exec("INSERT INTO mixed VALUES(10,'2')"), "numeric column takes precedence")
}

test "SQLite CHECK rolls back an INSERT SELECT batch and preserves prior transaction work" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE src(v INT); INSERT INTO src VALUES(4),(-2),(8);
        CREATE TABLE dst(id INTEGER PRIMARY KEY AUTOINCREMENT, val INT CHECK(val > 0));
        BEGIN; INSERT INTO dst(val) VALUES(1)"), db.last_error())
    assert(!db.exec("INSERT INTO dst(val) SELECT v FROM src") && db.last_code() == sqlite.SQLITE_CONSTRAINT, "batch fails")
    assert(db.in_transaction() && db.row_count("dst") == 1 && db.query_i64("SELECT seq FROM sqlite_sequence") == 1, "only failing batch undone")
    assert(db.exec("INSERT OR IGNORE INTO dst(val) SELECT v FROM src; COMMIT"), db.last_error())
    assert(db.query_i64("SELECT sum(val) FROM dst") == 13 && db.query_i64("SELECT seq FROM sqlite_sequence") == 4, "only invalid source row skipped")
}
