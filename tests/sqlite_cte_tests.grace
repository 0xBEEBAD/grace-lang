use std.sqlite.{Sqlite, SQLITE_BLOB, SQLITE_ERROR}
use std.enc
use std.str

test "WITH and nested queries share one positional and named binding map" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    var q = db.prepare("WITH input(v,label) AS (VALUES(?3,:label),(?1,:label)), changed AS (SELECT v+? AS n,label FROM input WHERE v>?) SELECT n,label,:label FROM changed ORDER BY n DESC LIMIT ? OFFSET ?")
    assert(q.is_valid(), q.last_error())
    assert q.param_count() == 8
    let r = q.bind_i64(1,3).bind_i64(3,7).bind_named_str("label","é").bind_i64(5,10).bind_i64(6,1).bind_i64(7,2).bind_i64(8,0).all()
    assert(r.len() == 2, db.last_error())
    assert r.i64(0,0) == 17 && r.i64(1,0) == 13 && r.str(1,1) == "é" && r.str(0,2) == "é"
    let again = q.reset().arg_i64(2).arg_null().arg_i64(8).arg_str("new").arg_i64(3).arg_i64(0).arg_i64(1).arg_i64(1).all()
    assert again.len() == 1 && again.i64(0,0) == 5 && again.str(0,1) == "new"
    assert r.str(0,1) == "é"
    var nested = db.prepare("SELECT (SELECT ?), d.n, EXISTS(SELECT ? WHERE ?), ? IN (SELECT ?) FROM (SELECT ? AS n) d")
    assert nested.param_count() == 6
    let a = nested.arg_i64(9).arg_i64(8).arg_bool(true).arg_i64(4).arg_i64(4).arg_i64(3).all()
    assert a.i64(0,0) == 9 && a.i64(0,1) == 3 && a.i64(0,2) == 1 && a.i64(0,3) == 1
}

test "CTEs resolve forward references and lexical shadowing without changing schema" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE base(x INTEGER); INSERT INTO base VALUES(42)")
    let before = db.to_bytes()
    let changes = db.total_changes()
    let r = db.query("WITH a(x) AS (SELECT v FROM base), base(v) AS (VALUES(7)) SELECT (WITH base(v) AS (VALUES(99)) SELECT x FROM a), (WITH base(v) AS (VALUES(6)) SELECT v FROM base), v FROM base")
    assert(r.len() == 1, db.last_error())
    assert r.i64(0,0) == 7 && r.i64(0,1) == 6 && r.i64(0,2) == 7
    assert db.query_i64("SELECT x FROM base") == 42
    assert !db.has_table("a") && db.table_names().len() == 1
    assert db.total_changes() == changes && before.eq(db.to_bytes())
    assert !db.exec("SELECT * FROM a")
    assert db.query_i64("WITH unused AS (SELECT * FROM missing) SELECT 7") == 7
}

test "materializations are shared per execution and refreshed by statement reset" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE t(x INTEGER); INSERT INTO t VALUES(1)")
    var q = db.prepare("WITH c(value,payload) AS MATERIALIZED (SELECT x,randomblob(16) FROM t) SELECT a.*,b.* FROM c a JOIN c b ON a.value=b.value ORDER BY a.value")
    let first = q.all()
    assert(first.len() == 1 && first.col_count() == 4, db.last_error())
    assert first.col_name(0) == "value" && first.col_name(1) == "payload"
    assert first.bytes(0,1).len() == 16 && first.bytes(0,1).eq(first.bytes(0,3))
    assert db.begin() && db.exec("INSERT INTO t VALUES(2)")
    let second = q.reset().all()
    assert second.len() == 2 && second.i64(1,0) == 2 && second.i64(1,2) == 2
    assert !second.bytes(0,1).eq(first.bytes(0,1)) && second.bytes(0,1).eq(second.bytes(0,3))
    assert db.rollback()
    let third = q.reset().all()
    assert third.len() == 1 && third.col_count() == 4 && third.i64(0,2) == 1
}

test "derived tables preserve columns, typed values, joins and compound ordering" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, label TEXT); INSERT INTO t VALUES(1,'a'),(2,'b'),(3,'c')")
    var q = db.prepare("WITH c(id,payload) AS NOT MATERIALIZED (VALUES(2.0,x'610062'),(1,x'00ff')) SELECT d.*,c.* FROM (SELECT * FROM t ORDER BY id DESC LIMIT ?) AS d LEFT JOIN c ON d.id=c.id ORDER BY d.id")
    let r = q.arg_i64(2).all()
    assert(r.len() == 2 && r.col_count() == 4, db.last_error())
    assert r.i64(0,0) == 2 && r.str(0,1) == "b" && r.col_type(0,3) == SQLITE_BLOB
    assert r.bytes(0,3).eq(enc.hex_decode("610062")) && r.is_null(1,2) && r.is_null(1,3)
    let b = db.query("SELECT t.label,z.n FROM t JOIN (WITH ids(k) AS (VALUES(3),(2)) SELECT k AS n FROM ids UNION ALL SELECT 1 ORDER BY n LIMIT 2) z ON z.n=t.id ORDER BY t.label")
    assert b.len() == 2 && b.str(0,0) == "a" && b.i64(1,1) == 2
    let v = db.query("SELECT * FROM (VALUES(1,2),(3,4)) WHERE column2=4")
    assert v.col_name(0) == "column1" && v.len() == 1 && v.i64(0,0) == 3
    let u = db.query("WITH c(n) AS (VALUES(4),(1)) SELECT n FROM c UNION ALL SELECT n FROM c ORDER BY n LIMIT 2 OFFSET 1")
    assert u.len() == 2 && u.i64(0,0) == 1 && u.i64(1,0) == 4
}

test "subquery comparisons preserve embedded zeros, NULL and storage classes" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    let r = db.query("WITH c(b) AS (VALUES(x'610062')) SELECT x'610062' IN (SELECT b FROM c), x'610063' IN (SELECT b FROM c), 'a' IN (SELECT b FROM c),NULL IN (SELECT b FROM c WHERE 0),NULL NOT IN (SELECT b FROM c WHERE 0),1 IN (SELECT NULL)")
    assert(r.len() == 1,db.last_error())
    assert r.i64(0,0) == 1 && r.i64(0,1) == 0 && r.i64(0,2) == 0
    assert !r.is_null(0,3) && r.i64(0,3) == 0 && r.i64(0,4) == 1 && r.is_null(0,5)
}

test "WITH supports writes, shared binding slots, RETURNING and atomic failures" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY,v TEXT NOT NULL)")
    var insert = db.prepare("WITH c(id,v) AS (VALUES(?,?),(?,?)) INSERT INTO t SELECT * FROM c RETURNING id,v")
    let r = insert.arg_i64(1).arg_str("one").arg_i64(2).arg_str("two").all()
    assert(r.len() == 2 && r.i64(0,0) == 1 && r.str(1,1) == "two", db.last_error())
    assert db.exec("INSERT INTO t WITH c(id) AS (VALUES(3)) SELECT id,'three' FROM c")
    assert !insert.reset().arg_i64(4).arg_str("four").arg_i64(1).arg_str("duplicate").run()
    assert db.row_count("t") == 3
    assert db.exec("WITH ids AS (SELECT id FROM t WHERE id<>1) UPDATE t SET v='ok' WHERE id IN (SELECT id FROM ids)")
    assert db.query_i64("SELECT count(*) FROM t WHERE v='ok'") == 2
    assert db.exec("WITH ids AS (SELECT id FROM t WHERE v='ok') DELETE FROM t WHERE id IN (SELECT id FROM ids)")
    assert db.row_count("t") == 1 && db.query_str("SELECT v FROM t") == "one"
}

test "WITH rejects cycles, invalid arity and malformed or unsupported subqueries" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE t(n); INSERT INTO t VALUES(7)")
    let bad = "WITH a AS (SELECT 1), A AS (SELECT 2) SELECT * FROM a;WITH a(x,y) AS (SELECT 1) SELECT * FROM a;WITH a AS (SELECT * FROM b), b AS (SELECT * FROM a) SELECT * FROM b;WITH t AS (SELECT * FROM t) SELECT * FROM t;WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT a.x+1 FROM c a,c b) SELECT * FROM c;WITH x AS (DELETE FROM t) SELECT 1;SELECT * FROM (VALUES(1),(2,3));SELECT * FROM (SELECT 1;SELECT (SELECT 1,2);SELECT 1 IN (SELECT 1,2);WITH a AS (SELECT n FROM t) SELECT missing FROM a;SELECT * FROM (SELECT bad FROM t);VALUES (1) LIMIT 1".split(";")
    for sql in bad {
        assert(!db.exec(sql) && db.last_code() == SQLITE_ERROR, sql)
        assert db.query_i64("SELECT n FROM t") == 7 && db.ok()
    }
}

test "schema virtual sources honor filters, projections, ordering and joins" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE a(x); CREATE TABLE b(y); CREATE INDEX by_y ON b(y)")
    let r = db.query("SELECT name, type FROM sqlite_master WHERE type='table' ORDER BY name DESC LIMIT 1")
    assert(r.len() == 1 && r.col_count() == 2 && r.str(0,0) == "b" && r.str(0,1) == "table", db.last_error())
    let j = db.query("WITH tables AS (SELECT name FROM sqlite_schema WHERE type='table') SELECT t.name,s.name FROM tables t JOIN sqlite_master s ON t.name=s.tbl_name WHERE s.type='index'")
    assert j.len() == 1 && j.str(0,0) == "b" && j.str(0,1) == "by_y"
    assert db.query_i64("SELECT count(*) FROM sqlite_schema") == 3
}

test "materialized rows keep tuple positions across block boundaries" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE nums(n INTEGER PRIMARY KEY)")
    var add = db.prepare("INSERT INTO nums VALUES(?)")
    assert db.begin()
    for i in 0..4101 { assert add.reset().arg_i64(i).run() }
    assert db.commit()
    let r = db.query("WITH c AS (SELECT n FROM nums) SELECT a.n,b.n FROM c a JOIN c b ON a.n=b.n WHERE a.n>=4095 ORDER BY a.n")
    assert(r.len() == 6,db.last_error())
    for i in 0..6 { assert r.i64(i,0) == 4095+i && r.i64(i,1) == 4095+i }
}

test "derived tables disambiguate names and qualified sort keys bind to the right source" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    let d = db.query("SELECT * FROM (SELECT 1 AS id,2 AS id,3 AS \"id:1\")")
    assert d.col_count() == 3 && d.col_name(1) == "id:1" && d.col_name(2) == "id:2"
    assert db.query_i64("WITH c(a,a) AS (VALUES(1,2)) SELECT \"a:1\" FROM c") == 2
    let j = db.query("WITH a(n) AS (VALUES(4),(2)) SELECT a.*,b.* FROM a JOIN a b ON b.n=b.n ORDER BY b.n,a.n DESC")
    assert(j.len() == 4,db.last_error())
    assert j.i64(0,0) == 4 && j.i64(0,1) == 2 && j.i64(1,0) == 2 && j.i64(1,1) == 2
    assert j.i64(2,0) == 4 && j.i64(2,1) == 4 && j.i64(3,0) == 2 && j.i64(3,1) == 4
    assert !db.exec("WITH c(x) AS (VALUES(1)) SELECT x FROM c a, c b")
    assert !db.exec("WITH c(x) AS (SELECT 1 WHERE 0) SELECT y FROM c")
}
