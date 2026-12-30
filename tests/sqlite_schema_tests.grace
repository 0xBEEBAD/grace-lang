use std.crypto
use std.enc
use std.fs
use std.sqlite
use std.sqlite.{Sqlite}
use std.str
use std.sys

fn schema_path() -> str {
    fs.path_join(sys.temp_dir(), "grace-sqlite-schema-" + enc.hex_encode_bytes(crypto.random_bytes(16)) + ".db")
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

test "AUTOINCREMENT tracks committed ids, ignored rows and transactional DDL" {
    var db = Sqlite.open_memory()
    assert(db.exec("BEGIN; CREATE TABLE scratch(id INTEGER PRIMARY KEY AUTOINCREMENT); ROLLBACK"), db.last_error())
    assert(!db.has_table("sqlite_sequence"), "sequence schema rolls back with table")
    assert(db.exec("CREATE TABLE Items(id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT UNIQUE)"), db.last_error())
    assert(db.has_table("sqlite_sequence") && db.row_count("sqlite_sequence") == 0, "empty until first insert")
    assert(!db.exec("DROP TABLE sqlite_sequence") && !db.exec("ALTER TABLE sqlite_sequence ADD COLUMN bad"), "protected schema")
    assert(!db.exec("CREATE INDEX bad ON sqlite_sequence(seq)"), "no user indexes on sqlite_sequence")
    assert(db.exec("BEGIN; INSERT INTO items VALUES(-3,'negative')"), db.last_error())
    assert(db.row_count("sqlite_sequence") == 1 && db.query_i64("SELECT seq FROM sqlite_sequence") == 0, "negative key starts at zero")
    assert(db.rollback() && db.row_count("sqlite_sequence") == 0, "first sequence insert undone")
    assert(db.exec("INSERT INTO items VALUES(9,'a'); DELETE FROM items; INSERT INTO items(code) VALUES('b')"), db.last_error())
    assert(db.last_insert_rowid() == 10 && db.query_i64("SELECT seq FROM sqlite_sequence WHERE name='Items'") == 10, "no reuse after delete")
    assert(db.exec("BEGIN; SAVEPOINT s; INSERT INTO items VALUES(50,'c'); ROLLBACK TO s; RELEASE s; COMMIT"), db.last_error())
    assert(db.query_i64("SELECT seq FROM sqlite_sequence") == 10, "undo watermark")
    assert(!db.exec("INSERT INTO items(code) VALUES('c'),('b')"), "duplicate aborts statement")
    assert(db.query_i64("SELECT seq FROM sqlite_sequence") == 10, "failed batch consumes no keys")
    let before_ignore = db.last_insert_rowid()
    assert(db.exec("INSERT OR IGNORE INTO items(code) VALUES('b')"), db.last_error())
    assert(db.query_i64("SELECT seq FROM sqlite_sequence") == 11 && db.last_insert_rowid() == before_ignore, "ignored id without last insert change")
    assert(db.exec("INSERT INTO items(code) VALUES('b') ON CONFLICT(code) DO UPDATE SET code='c'"), db.last_error())
    assert(db.query_i64("SELECT seq FROM sqlite_sequence") == 12, "upsert allocates candidate id")
    assert(db.exec("BEGIN; DROP TABLE items; ROLLBACK"), db.last_error())
    assert(db.query_i64("SELECT seq FROM sqlite_sequence") == 12, "rolled back drop restores high watermark")
    assert(db.exec("DROP TABLE items") && db.has_table("sqlite_sequence") && db.row_count("sqlite_sequence") == 0, "drop removes only sequence row")
    assert(Sqlite.from_bytes(db.to_bytes()).is_valid(), "empty sequence table round trip")
}

test "AUTOINCREMENT respects a reset sequence, live ids and exhaustion" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE ids(k INTEGER, PRIMARY KEY(k AUTOINCREMENT)); INSERT INTO ids DEFAULT VALUES"), db.last_error())
    assert(db.exec("UPDATE sqlite_sequence SET seq=100; INSERT INTO ids DEFAULT VALUES") && db.last_insert_rowid() == 101, "manual advance")
    assert(db.exec("UPDATE sqlite_sequence SET seq=3; INSERT INTO ids DEFAULT VALUES") && db.last_insert_rowid() == 102, "cannot reuse a live key")
    assert(db.exec("DELETE FROM ids; DELETE FROM sqlite_sequence; INSERT INTO ids DEFAULT VALUES") && db.last_insert_rowid() == 1, "explicit reset")
    assert(db.exec("INSERT INTO ids VALUES(9223372036854775807); DELETE FROM ids"), db.last_error())
    var loaded = Sqlite.from_bytes(db.to_bytes())
    assert(loaded.is_valid(), loaded.last_error())
    assert(!loaded.exec("INSERT INTO ids DEFAULT VALUES") && loaded.last_code() == sqlite.SQLITE_FULL, "no wrap at maximum id")
    assert(loaded.exec("INSERT INTO ids VALUES(5)") && loaded.last_insert_rowid() == 5, "explicit lower key remains legal")
}

test "SQLite exchanges deleted high ids and table-level key indexes with the CLI" {
    if str.len(sys.find_in_path("sqlite3")) > 0 {
        let path = schema_path()
        let _ = sqlite_cli(path, "CREATE TABLE Events(id INTEGER PRIMARY KEY AUTOINCREMENT, label TEXT UNIQUE);
            INSERT INTO Events VALUES(99, 'gone'); DELETE FROM Events;
            CREATE TABLE Keys(a TEXT, b TEXT, CONSTRAINT second UNIQUE(b), PRIMARY KEY(a)) STRICT;
            INSERT INTO Keys VALUES('i','j')")
        var db = Sqlite.open(path)
        assert(db.is_valid(), db.last_error())
        assert(db.exec("INSERT INTO Events(label) VALUES('grace')") && db.last_insert_rowid() == 100, "load CLI high id")
        assert(!db.exec("INSERT INTO Keys VALUES('z','j')") && !db.exec("INSERT INTO Keys VALUES('i','z')"), "both keys enforced")
        assert(db.exec("ALTER TABLE Keys ADD COLUMN n INT NOT NULL DEFAULT 1"), db.last_error())
        assert(db.exec("CREATE TABLE Other(v TEXT, id INTEGER, UNIQUE(v), PRIMARY KEY(id AUTOINCREMENT)) STRICT"), db.last_error())
        assert(db.exec("INSERT INTO Other(id) VALUES(71); DELETE FROM Other"), db.last_error())
        db.close()
        let result = sqlite_cli(path, "PRAGMA integrity_check; SELECT label,id FROM Events; SELECT a,b,n FROM Keys;
            INSERT INTO Other(v) VALUES('cli'); SELECT id FROM Other; SELECT name,seq FROM sqlite_sequence ORDER BY name")
        assert(result == "ok\ngrace|100\ni|j|1\n72\nEvents|100\nOther|72", "CLI checks Grace file: " + result)
        var again = Sqlite.open(path)
        assert(again.is_valid() && again.exec("INSERT INTO Other(v) VALUES('next')") && again.last_insert_rowid() == 73, "reuse CLI update")
        assert(again.exec("DROP TABLE Other") && again.row_count("sqlite_sequence") == 1, "preserve unrelated sequence")
        again.close()
        assert(sqlite_cli(path, "PRAGMA integrity_check; SELECT name,seq FROM sqlite_sequence") == "ok\nEvents|100", "sequence remains valid")
        assert(fs.remove(path), "remove fixture")
    }
}

test "STRICT preserves ANY storage and enforces type constraints on every write path" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE typed(id INTEGER PRIMARY KEY AUTOINCREMENT, n INT NOT NULL, t TEXT, r REAL, b BLOB, a ANY) STRICT"), db.last_error())
    assert(db.exec("INSERT INTO typed(n,t,r,a) VALUES('  +1.5e1 ',1.0,'3.50','000123')"), db.last_error())
    let row = db.query("SELECT n,t,r,b,a FROM typed WHERE id=1")
    assert(row.col_type(0,0) == sqlite.SQLITE_INT && row.i64(0,0) == 15, "lossless numeric coercion")
    assert(row.col_type(0,1) == sqlite.SQLITE_TEXT && row.str(0,1) == "1.0", "real to text")
    assert(row.col_type(0,2) == sqlite.SQLITE_REAL && row.f64(0,2) == 3.5, "text to real")
    assert(row.is_null(0,3) && row.col_type(0,4) == sqlite.SQLITE_TEXT && row.str(0,4) == "000123", "ANY unchanged")
    assert(!db.exec("INSERT INTO typed(n) VALUES('12x')") && db.last_code() == sqlite.SQLITE_CONSTRAINT, "reject numeric prefix")
    assert(!db.exec("INSERT INTO typed(n) VALUES('1e')"), "reject incomplete exponent")
    assert(!db.exec("INSERT INTO typed(n) VALUES('9223372036854775808')"), "reject integer overflow")
    assert(!db.exec("INSERT OR IGNORE INTO typed(n) VALUES(2.5)"), "type errors are not ignored")
    assert(!db.exec("INSERT INTO typed(n,b) VALUES(2,'text')"), "text is not blob")
    assert(db.exec("INSERT INTO typed(n) SELECT t FROM typed WHERE id=1"), "insert select coerces numeric text")
    assert(!db.exec("INSERT INTO typed(n) SELECT 'oops'"), "insert select enforces STRICT")
    assert(!db.exec("UPDATE typed SET n='wrong' WHERE id=1"), "fast update type failure")
    assert(!db.exec("UPDATE typed SET n='wrong',t='changed'"), "general update type failure")
    assert(!db.exec("INSERT INTO typed(id,n) VALUES(1,2) ON CONFLICT(id) DO UPDATE SET r='oops'"), "upsert type failure")
    assert(db.query_i64("SELECT n FROM typed WHERE id=1") == 15 && db.query_i64("SELECT seq FROM sqlite_sequence") == 2, "failed changes rolled back")
    var ins = db.prepare("INSERT INTO typed(n,b) VALUES(?,?)")
    assert(ins.arg_str("abc").arg_bytes(Bytes.zeroed(2)).exec() == -1, "prepared insert rejects invalid integer")
    assert(ins.reset().arg_str("9223372036854775807").arg_bytes(Bytes.zeroed(2)).exec() == 1, "bound int64 max")
    assert(ins.reset().arg_str("-9223372036854775808").arg_bytes(Bytes.zeroed(0)).exec() == 1, "bound int64 min")
    assert(db.query_i64("SELECT n FROM typed WHERE id=3") == 9223372036854775807, "no precision loss")
    assert(db.query_i64("SELECT n FROM typed WHERE id=4") == -9223372036854775807 - 1, "negative bound")
    assert(db.exec("ALTER TABLE typed ADD COLUMN extra INT DEFAULT '012'"), db.last_error())
    assert(!db.exec("ALTER TABLE typed ADD COLUMN invalid INT DEFAULT 'bad'"), "reject invalid default for existing rows")
    assert(!db.exec("ALTER TABLE typed ADD COLUMN missing") && !db.exec("ALTER TABLE typed ADD COLUMN bad BOOL"), "STRICT column type required")
    var again = Sqlite.from_bytes(db.to_bytes())
    assert(again.is_valid(), again.last_error())
    assert(again.query_i64("SELECT sum(extra) FROM typed") == 48, "typed added default restored")
    assert(!again.exec("INSERT INTO typed(n) VALUES('bad')"), "STRICT survives ALTER and file round trip")
}

test "STRICT declarations and table constraints reject unsupported semantics" {
    var db = Sqlite.open_memory()
    assert(!db.exec("CREATE TABLE bad(x) STRICT"), "missing type")
    assert(!db.exec("CREATE TABLE bad(x NUMERIC) STRICT"), "unsupported type")
    assert(!db.exec("CREATE TABLE bad(x INT PRIMARY KEY AUTOINCREMENT)"), "AUTOINCREMENT only on INTEGER")
    assert(!db.exec("CREATE TABLE bad(x INT, PRIMARY KEY(x AUTOINCREMENT))"), "bad table autoincrement")
    assert(!db.exec("CREATE TABLE bad(x INT, PRIMARY KEY(other))"), "unknown key")
    assert(!db.exec("CREATE TABLE bad(x INT PRIMARY KEY, y INTEGER, PRIMARY KEY(y))"), "duplicate primary key")
    assert(!db.exec("CREATE TABLE bad(x INT, y INT, UNIQUE(x,missing))"), "unknown composite column")
    assert(!db.exec("CREATE TABLE bad(x INT, UNIQUE(x DESC ASC))"), "invalid sort direction")
    assert(!db.exec("CREATE TABLE bad(x INT, CONSTRAINT ck FOREIGN KEY(x) REFERENCES other(k,k) MATCH SIMPLE)"), "unsupported constraint")
    assert(!db.exec("CREATE TABLE sqlite_sequence(name,seq)"), "protected name")
    assert(!db.has_table("bad") && !db.has_table("sqlite_sequence"), "no partial schema effects")
    assert(db.exec("CREATE TABLE keys(a TEXT, b INT, PRIMARY KEY(a), UNIQUE(b)) STRICT"), db.last_error())
    let info = db.query("PRAGMA table_info(keys)")
    assert(info.i64(0,3) == 1 && info.i64(0,5) == 1, "non-rowid STRICT primary key implies not null")
    assert(!db.exec("INSERT INTO keys VALUES(NULL,12)"), "strict primary key rejects NULL")
    assert(db.exec("INSERT INTO keys VALUES('a',NULL),('b',NULL)"), "nullable unique permits multiple NULL")
    assert(!db.exec("INSERT INTO keys VALUES('a',4)"), "table-level primary key")
    assert(db.exec("CREATE TABLE defaults(n INT DEFAULT 'invalid') STRICT"), "default checked at use")
    assert(!db.exec("INSERT INTO defaults DEFAULT VALUES") && db.exec("INSERT INTO defaults VALUES(1)"), "default coercion")
}

test "SQLite CLI integer-encoded REALs and STRICT defaults round trip" {
    if str.len(sys.find_in_path("sqlite3")) > 0 {
        let path = schema_path()
        let _ = sqlite_cli(path, "CREATE TABLE readings(id INTEGER PRIMARY KEY, r REAL UNIQUE, a ANY, n INT DEFAULT '0012') STRICT;
            INSERT INTO readings(r,a) VALUES(3.0, '001'), (4.25, 5)")
        var db = Sqlite.open(path)
        assert(db.is_valid(), db.last_error())
        let row = db.query("SELECT r,a FROM readings WHERE id=1")
        assert(row.col_type(0,0) == sqlite.SQLITE_REAL && row.f64(0,0) == 3.0 && row.str(0,1) == "001", "decode integral REAL and ANY")
        assert(db.exec("INSERT INTO readings(r,a) VALUES('5','006')"), db.last_error())
        db.close()
        let result = sqlite_cli(path, "PRAGMA integrity_check; SELECT typeof(r),typeof(a),a,n FROM readings ORDER BY id")
        assert(result == "ok\nreal|text|001|12\nreal|integer|5|12\nreal|text|006|12", "STRICT storage classes: " + result)
        assert(fs.remove(path), "remove fixture")
    }
}

test "SQLite reads pre-ALTER records and applies declared defaults without replacing explicit nulls" {
    if str.len(sys.find_in_path("sqlite3")) > 0 {
        let path = schema_path()
        let _ = sqlite_cli(path, "CREATE TABLE records(id INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT, UNIQUE(v)) STRICT;
            INSERT INTO records(v) VALUES('before');
            ALTER TABLE records ADD COLUMN n INT DEFAULT '0012';
            INSERT INTO records(v,n) VALUES('middle',NULL);
            ALTER TABLE records ADD COLUMN measurement REAL DEFAULT 2;
            CREATE INDEX by_n ON records(n);
            CREATE TABLE ordinary(x); INSERT INTO ordinary VALUES(1);
            ALTER TABLE ordinary ADD COLUMN s TEXT DEFAULT 17")
        var db = Sqlite.open(path)
        assert(db.is_valid(), db.last_error())
        let rows = db.query("SELECT n,measurement FROM records ORDER BY id")
        assert(rows.len() == 2 && rows.i64(0,0) == 12 && rows.is_null(1,0), "materialize only missing defaults")
        assert(rows.col_type(0,1) == sqlite.SQLITE_REAL && rows.f64(1,1) == 2.0, "REAL default")
        assert(db.query("SELECT s FROM ordinary").col_type(0,0) == sqlite.SQLITE_TEXT, "TEXT default")
        assert(db.exec("INSERT INTO records(v) VALUES('after')"), db.last_error())
        db.close()
        let result = sqlite_cli(path, "PRAGMA integrity_check; SELECT id,n,measurement FROM records ORDER BY id; SELECT typeof(s),s FROM ordinary")
        assert(result == "ok\n1|12|2.0\n2||2.0\n3|12|2.0\ntext|17", "old and new rows: " + result)
        assert(fs.remove(path), "remove fixture")
    }
}

test "SQLite decimal overflow never wraps into an integer key or STRICT column" {
    var db = Sqlite.open_memory()
    let literals = db.query("SELECT 9223372036854775808,-9223372036854775808,-9223372036854775809,18446744073709551616")
    assert(literals.col_type(0,0) == sqlite.SQLITE_REAL && literals.col_type(0,2) == sqlite.SQLITE_REAL, "out of range literals use REAL")
    assert(literals.col_type(0,1) == sqlite.SQLITE_INT && literals.i64(0,1) == -9223372036854775807 - 1, "unary minimum remains exact")
    assert(literals.col_type(0,3) == sqlite.SQLITE_REAL && literals.f64(0,3) > 1.8e19, "positive overflow cannot wrap to zero")
    assert(db.exec("CREATE TABLE bounds(k INTEGER PRIMARY KEY AUTOINCREMENT, n INT DEFAULT -9223372036854775808) STRICT"), db.last_error())
    assert(!db.exec("INSERT INTO bounds(k) VALUES(9223372036854775808)"), "reject positive rowid overflow")
    assert(!db.exec("INSERT INTO bounds(n) VALUES(-9223372036854775809)"), "reject negative int overflow")
    assert(db.row_count("sqlite_sequence") == 0, "no sequence side effects")
    assert(db.exec("INSERT INTO bounds DEFAULT VALUES") && db.last_insert_rowid() == 1, db.last_error())
    var again = Sqlite.from_bytes(db.to_bytes())
    assert(again.is_valid() && again.query_i64("SELECT n FROM bounds") == -9223372036854775807 - 1, "signed default round trip")
}
