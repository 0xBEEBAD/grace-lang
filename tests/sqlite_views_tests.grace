use std.sqlite.{Sqlite, SQLITE_ERROR}
use std.fs
use std.sys
use std.str

fn view_cli(path: str, sql: str) -> str {
    var args = StrVec.new()
    args.push(sys.find_in_path("sqlite3"))
    args.push(path)
    args.push(sql)
    let rc = sys.exec_capture(args)
    assert(rc == 0, sys.last_stderr())
    str.trim(sys.last_stdout())
}

test "view definitions have private scope and refresh when base rows change" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, s TEXT); INSERT INTO t VALUES(1,'a'),(2,'b'),(3,'c')")
    assert(db.exec("CREATE VIEW IF NOT EXISTS Filtered(k,label) AS SELECT id,s FROM t WHERE id>1"),db.last_error())
    assert db.exec("CREATE VIEW totals AS WITH a(n) AS (SELECT k FROM Filtered) SELECT sum(n) AS total FROM a")
    var q = db.prepare("SELECT total FROM totals")
    assert(q.query_i64() == 5,q.last_error())
    assert db.query_i64("WITH t AS (SELECT 40 AS id,'caller' AS s) SELECT total FROM totals") == 5
    assert db.query_i64("WITH totals AS (SELECT 77 AS total) SELECT total FROM totals") == 77
    assert db.exec("INSERT INTO t VALUES(4,'d')")
    assert q.reset().query_i64() == 9
    let rows = db.query("SELECT a.label,b.label FROM Filtered AS a JOIN Filtered AS b ON b.k=a.k+1 ORDER BY a.k")
    assert rows.len() == 2 && rows.str(0,0) == "b" && rows.str(1,1) == "d"
    assert db.query("PRAGMA table_info(Filtered)").str(1,1) == "label"
    assert db.query_str("SELECT sql FROM sqlite_master WHERE name='Filtered'") == "CREATE VIEW Filtered(k,label) AS SELECT id,s FROM t WHERE id>1"
    assert db.query_i64("SELECT count(*) FROM sqlite_schema WHERE type='view' AND rootpage=0") == 2
}

test "view schema changes respect statement errors, savepoints and prepared queries" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE VIEW v AS SELECT 42 AS n")
    var q = db.prepare("SELECT n FROM v")
    assert q.query_i64() == 42
    assert db.exec("BEGIN; SAVEPOINT s; DROP VIEW v; CREATE VIEW v AS SELECT 7 AS n")
    assert q.reset().query_i64() == 7
    assert db.exec("ROLLBACK TO s; COMMIT")
    assert q.reset().query_i64() == 42
    assert !db.exec("INSERT INTO v VALUES(1)") && !db.exec("DELETE FROM v")
    assert !db.exec("DROP TABLE IF EXISTS v")
    assert !db.exec("CREATE TABLE v(x)")
    assert !db.exec("CREATE VIEW bad AS SELECT ?")
    assert db.exec("CREATE VIEW a AS SELECT * FROM b; CREATE VIEW b AS SELECT * FROM a")
    assert !db.exec("SELECT * FROM a") && db.last_code() == SQLITE_ERROR
    assert db.exec("DROP VIEW b; CREATE VIEW b AS SELECT 5 AS n")
    assert db.query_i64("SELECT n FROM a") == 5
    assert db.exec("DROP VIEW v; DROP VIEW IF EXISTS v")
    assert !db.exec("SELECT * FROM v")
}

test "SQLite views persist across rollback, WAL checkpoint, backup and native file exchange" {
    let dir = fs.make_temp_dir("grace-views-")
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "views.db")
    let backup = fs.path_join(dir, "saved.db")
    let cli = sys.find_in_path("sqlite3") != ""
    let schema = "CREATE TABLE t(k INTEGER PRIMARY KEY,v TEXT); INSERT INTO t VALUES(1,'alpha'); CREATE VIEW first_view AS SELECT v FROM t WHERE k=1"
    if cli { let _ = view_cli(path, schema) }
    var db = Sqlite.open(path)
    assert(db.is_valid(),db.last_error())
    if !cli { assert db.exec(schema) }
    assert db.query_str("SELECT v FROM first_view") == "alpha"
    assert db.wal_mode()
    assert db.exec("CREATE VIEW second_view(name) AS SELECT upper(v) FROM first_view")
    assert db.exec("BEGIN; DROP VIEW first_view; ROLLBACK")
    assert db.exec("UPDATE t SET v='bravo'")
    assert db.backup_to(backup)
    assert db.checkpoint()
    db.close()
    var saved = Sqlite.open_readonly(backup)
    assert(saved.query_str("SELECT name FROM second_view") == "BRAVO",saved.last_error())
    saved.close()
    if cli {
        assert view_cli(path, "PRAGMA integrity_check; SELECT name FROM second_view") == "ok\nBRAVO"
        assert view_cli(backup, "SELECT count(*) FROM sqlite_schema WHERE type='view' AND rootpage=0") == "2"
    }
}

test "view metadata resolves nested sources without running user expressions" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE base(id INTEGER PRIMARY KEY, name TEXT, price REAL)")
    assert db.exec("CREATE VIEW v AS SELECT *,zeroblob(1000000001) AS too_big FROM base")
    assert db.exec("CREATE VIEW nested AS WITH a AS (SELECT name,price,id FROM v) SELECT a.* FROM a")
    let info = db.query("PRAGMA table_info(nested)")
    assert(info.len() == 3,db.last_error())
    assert info.str(0,2) == "TEXT" && info.str(1,2) == "REAL" && info.str(2,2) == "INTEGER"
    assert db.exec("INSERT INTO base VALUES(1,'one',1.0)")
    let fields = db.query("PRAGMA table_xinfo(v)")
    assert fields.len() == 4 && fields.str(3,1) == "too_big" && fields.str(3,2) == ""
    assert db.exec("CREATE VIEW nums AS WITH RECURSIVE c(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM c) SELECT n FROM c")
    assert db.query("PRAGMA table_info(nums)").str(0,1) == "n"
}

test "prepared wildcard metadata tracks the current schema without stepping" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE things(a TEXT,b INT); CREATE VIEW vv AS SELECT * FROM things")
    var q = db.prepare("SELECT * FROM vv")
    assert q.col_count() == 2 && q.col_name(1) == "b"
    assert db.exec("ALTER TABLE things ADD COLUMN c BLOB")
    assert q.col_count() == 3 && q.col_name(2) == "c"
    var union_q = db.prepare("SELECT v.*,42 AS marker FROM vv AS v UNION ALL SELECT 1,2,3,4")
    assert union_q.col_count() == 4 && union_q.col_name(3) == "marker"
    assert q.all().len() == 0 && db.ok()
}
