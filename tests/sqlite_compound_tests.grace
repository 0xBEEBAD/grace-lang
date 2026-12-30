use std.sqlite.{Sqlite}

test "compound SELECT shares parameters and applies final order and limit once" {
    var db = Sqlite.open_memory()
    var q = db.prepare("SELECT ? AS v UNION ALL SELECT :x UNION ALL SELECT ? ORDER BY v DESC LIMIT ? OFFSET ?")
    assert(q.is_valid(), db.last_error())
    assert q.param_count() == 5
    let rows = q.arg_i64(4).arg_i64(9).arg_i64(2).arg_i64(1).arg_i64(1).all()
    assert rows.len() == 1 && rows.i64(0, 0) == 4
    assert db.query("SELECT 1 LIMIT 0").len() == 0
    let r = db.query("SELECT 5 UNION SELECT 2 INTERSECT SELECT 5 EXCEPT SELECT 2")
    assert r.len() == 1 && r.i64(0, 0) == 5
    assert db.query("SELECT 4 UNION ALL SELECT 4 EXCEPT SELECT 4").len() == 0
    assert db.query("SELECT 3 UNION SELECT 1,2").len() == 0 && !db.ok()
}

test "compound and DISTINCT compare typed binary values and numeric equivalents" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE vals(x); INSERT INTO vals VALUES (2),(2),(1),(1.0),(NULL),(NULL),('a'),(x'61'),(x'6100'),(x'6101')")
    let rows = db.query("SELECT x FROM vals UNION SELECT x FROM vals WHERE 0")
    assert(rows.len() == 7, db.last_error())
    assert rows.is_null(0,0) && rows.i64(2,0) == 2 && rows.str(3,0) == "a"
    assert db.query("SELECT DISTINCT x FROM vals").len() == 7
    assert db.query("SELECT x FROM vals INTERSECT SELECT NULL").len() == 1
    let ordered = db.query("SELECT x FROM vals ORDER BY x ASC NULLS LAST")
    assert ordered.i64(0,0) == 1 && ordered.is_null(9,0)
    assert db.query("SELECT x FROM vals ORDER BY x DESC NULLS FIRST").is_null(0,0)
    assert db.query("SELECT 2 AS a UNION ALL SELECT NULL ORDER BY 1 ASC NULLS LAST").is_null(1,0)
}

test "integer versus real comparisons preserve differences above 2^53" {
    var db = Sqlite.open_memory()
    assert db.query("SELECT 9007199254740993 UNION SELECT 9007199254740992.0").len() == 2
    assert db.query_i64("SELECT 9007199254740993 > 9007199254740992.0") == 1
    assert db.query_i64("SELECT -1.5 < -1") == 1
}

test "INSERT rejects mismatched input widths atomically" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE a(k INTEGER PRIMARY KEY,v INTEGER DEFAULT 4)")
    assert !db.exec("INSERT INTO a VALUES(1,2),(3)")
    assert !db.exec("INSERT INTO a(k) VALUES(1,2)")
    assert !db.exec("INSERT INTO a SELECT 1 WHERE 0")
    assert !db.exec("INSERT INTO a VALUES()")
    assert db.row_count("a") == 0
    assert db.exec("INSERT INTO a DEFAULT VALUES")
    assert db.query_i64("SELECT v FROM a") == 4
}

test "unsupported write clauses never widen the set of changed rows" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY); INSERT INTO t VALUES(1),(2)")
    assert !db.exec("DELETE FROM t LIMIT 1")
    assert !db.exec("UPDATE t SET id=3 ORDER BY id LIMIT 1")
    assert !db.exec("INSERT INTO t(1) VALUES(3)")
    assert db.row_count("t") == 2
}
