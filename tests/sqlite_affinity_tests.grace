use std.sqlite.{Sqlite}
use std.sys
use std.str

test "ordinary column affinity matches SQLite across scans, joins and writes" {
    var db = Sqlite.open_memory()
    let setup = "CREATE TABLE a(i INTEGER, r REAL, n NUMERIC, t TEXT); INSERT INTO a VALUES('3.0e+5','2','2.25',1.0); CREATE TABLE b(x TEXT); INSERT INTO b VALUES('0300000'),('not numeric')"
    assert db.exec(setup)
    let checks = "SELECT typeof(i),typeof(r),typeof(n),typeof(t),t,i='300000',r BETWEEN '1' AND '3',n IN ('2.25'),t=1.0 FROM a"
    let rows = db.query(checks)
    assert(rows.len() == 1, db.last_error())
    let result = rows.str(0,0)+"|"+rows.str(0,1)+"|"+rows.str(0,2)+"|"+rows.str(0,3)+"|"+rows.str(0,4)+"|"+str.from_i64(rows.i64(0,5))+"|"+str.from_i64(rows.i64(0,6))+"|"+str.from_i64(rows.i64(0,7))+"|"+str.from_i64(rows.i64(0,8))
    assert(result == "integer|real|real|text|1.0|1|1|1|1", result)
    if sys.find_in_path("sqlite3") != "" {
        var args = StrVec.new()
        args.push(sys.find_in_path("sqlite3"))
        args.push(":memory:")
        args.push(setup + "; " + checks)
        assert sys.exec_capture(args) == 0 && str.trim(sys.last_stdout()) == result
    }
    assert db.query_i64("SELECT count(*) FROM a JOIN b ON i=x") == 1
    assert db.query_i64("SELECT count(*) FROM b JOIN a ON x=i") == 1
    assert db.exec("UPDATE a SET i='8' WHERE i='300000' AND t=1.0")
    assert db.query_i64("SELECT i FROM a") == 8
    assert db.exec("CREATE TABLE s(x ANY) STRICT; INSERT INTO s VALUES('003')")
    assert db.query_i64("SELECT count(*) FROM s WHERE x=3") == 0
}

test "indexed equality and uniqueness preserve exact mixed numeric keys" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, v UNIQUE, n INTEGER, t TEXT); INSERT INTO t VALUES(1,0.0,'42',42),(2,9007199254740993,8,'abc')")
    assert !db.exec("INSERT INTO t VALUES(3,0,8,'abc')")
    assert db.exec("INSERT INTO t VALUES(3,9007199254740992.0,7,'def')")
    assert db.query_i64("SELECT id FROM t WHERE v=9007199254740993") == 2
    assert db.query_i64("SELECT id FROM t WHERE v=9007199254740992") == 3
    assert db.query_i64("SELECT id FROM t WHERE v=0") == 1
    assert db.query_i64("SELECT id FROM t WHERE n='042'") == 1
    assert db.exec("CREATE INDEX nn ON t(n); CREATE INDEX tt ON t(t)")
    var stmt = db.prepare("SELECT id FROM t WHERE n=?")
    assert stmt.arg_str(" 4.2e1 ").step() && stmt.col_i64(0) == 1 && !stmt.step()
    assert db.query_i64("SELECT id FROM t WHERE t=42") == 1
    assert db.query_i64("SELECT sum(id) FROM t WHERE n='042'") == 1
    assert db.query_i64("SELECT id FROM t WHERE n='042' ORDER BY id DESC LIMIT 1") == 1
    assert db.query_json("SELECT id FROM t WHERE n='042'") == "[{\"id\":1}]"
}

test "numeric casts consume prefixes without changing column coercion" {
    var db = Sqlite.open_memory()
    let row = db.query("SELECT CAST('123e2' AS INTEGER), CAST('  -12.5e1x' AS NUMERIC), CAST('1.75x' AS DECIMAL(6,2)), CAST('99e+oops' AS REAL), typeof(CAST(3.0 AS NUMERIC)), CAST('92233720368547758080' AS INTEGER)")
    assert(row.len() == 1, db.last_error())
    assert row.i64(0,0) == 123 && row.i64(0,1) == -125
    assert row.f64(0,2) == 1.75 && row.f64(0,3) == 99.0
    assert row.str(0,4) == "real" && row.i64(0,5) == 9223372036854775807
    assert db.exec("CREATE TABLE t(n NUMERIC); INSERT INTO t VALUES('99e+oops')")
    assert db.query("SELECT n FROM t").str(0,0) == "99e+oops"
}
