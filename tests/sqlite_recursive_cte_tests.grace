use std.sqlite.{Sqlite, SQLITE_ERROR}
use std.str
use std.sys

test "recursive terms share positional and named bindings across resets" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    var seq = db.prepare("WITH RECURSIVE seq(n) AS (VALUES(?) UNION ALL SELECT n+:step FROM seq WHERE n<? LIMIT ? OFFSET ?) SELECT n,:step FROM seq ORDER BY n")
    assert(seq.is_valid() && seq.param_count() == 5,seq.last_error())
    let first = seq.arg_i64(3).arg_i64(2).arg_i64(13).arg_i64(3).arg_i64(2).all()
    assert(first.len() == 3,db.last_error())
    assert first.i64(0,0) == 7 && first.i64(2,0) == 11 && first.i64(2,1) == 2
    let second = seq.reset().arg_i64(1).arg_i64(3).arg_i64(5).arg_i64(-1).arg_i64(-3).all()
    assert second.len() == 3 && second.i64(0,0) == 1 && second.i64(2,0) == 7 && second.i64(2,1) == 3
    assert seq.reset().arg_i64(1).arg_i64(1).arg_i64(9).arg_i64(0).arg_i64(0).all().len() == 0 && db.ok()
    assert !seq.reset().arg_i64(1).arg_i64(1).arg_i64(3).arg_null().arg_i64(0).run()
    assert !db.has_table("seq")
}

test "work queue termination uses inner and outer LIMIT after the correct offsets" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    var stream = db.prepare("WITH RECURSIVE s(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM s) SELECT x*2 AS doubled FROM s WHERE x%3=0 LIMIT ? OFFSET ?")
    let rows = stream.arg_i64(3).arg_i64(5).all()
    assert(rows.len() == 3 && rows.col_name(0) == "doubled",db.last_error())
    assert rows.i64(0,0) == 36 && rows.i64(1,0) == 42 && rows.i64(2,0) == 48
    assert stream.reset().arg_i64(0).arg_i64(0).all().len() == 0 && db.ok()
    assert db.query_i64("WITH s(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM s LIMIT 1 OFFSET 100000) SELECT x FROM s") == 100001
    assert db.query_i64("WITH RECURSIVE s(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM s WHERE n<100000) SELECT sum(n) FROM s") == 5000050000
    assert db.query_i64("WITH RECURSIVE s(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM s LIMIT 8 OFFSET 2) SELECT n FROM s ORDER BY n DESC LIMIT 1 OFFSET 1") == 9
}

test "recursive UNION eliminates cycles and retains typed binary values" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    let data = db.query("WITH RECURSIVE t(v) AS (VALUES(NULL),(NULL),(1),(1.0),('a'),(x'61'),(x'610062'),(x'610063'),(x'610062'),(9007199254740992.0),(9007199254740993) UNION SELECT v FROM t) SELECT typeof(v),hex(v) FROM t")
    assert(data.len() == 8,db.last_error())
    assert data.str(0,0) == "null" && data.str(1,0) == "integer"
    assert data.str(2,0) == "text" && data.str(3,0) == "blob"
    assert data.str(4,1) == "610062" && data.str(5,1) == "610063"
    assert data.str(6,0) == "real" && data.str(7,0) == "integer"
    assert db.query_i64("WITH t(x) AS (VALUES(1),(1) UNION ALL SELECT x FROM t LIMIT 9) SELECT count(*) FROM t") == 9
    assert db.query_i64("WITH t(x) AS (VALUES(1),(1) UNION SELECT x FROM t LIMIT 9) SELECT count(*) FROM t") == 1
    assert db.query_i64("WITH t(x) AS (VALUES(1) UNION SELECT 1-x FROM t) SELECT count(*) FROM t") == 2
}

test "recursive joins share graph data, reuse materializations and keep schema isolated" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE edges(src INTEGER, dst INTEGER); INSERT INTO edges VALUES(1,2),(1,3),(2,3),(2,4),(4,1),(5,6)")
    let before = db.to_bytes()
    let r = db.query("WITH RECURSIVE path(n) AS (VALUES(1) UNION SELECT e.dst FROM path p JOIN edges e ON e.src=p.n) SELECT a.n,b.n FROM path a JOIN path b ON a.n=b.n ORDER BY b.n")
    assert(r.len() == 4,db.last_error())
    for i in 0..4 { assert r.i64(i,0) == i+1 && r.i64(i,1) == i+1 }
    assert before.eq(db.to_bytes()) && !db.has_table("path")
    assert db.exec("CREATE TABLE visited(n INTEGER PRIMARY KEY)")
    var insert = db.prepare("WITH RECURSIVE p(n) AS (VALUES(?) UNION SELECT dst FROM edges JOIN p ON src=p.n) INSERT INTO visited SELECT n FROM p RETURNING n")
    let found = insert.arg_i64(1).all()
    assert found.len() == 4 && db.row_count("visited") == 4
    assert !insert.reset().arg_i64(2).run() && db.row_count("visited") == 4
    assert db.query_i64("WITH RECURSIVE t(n) AS (VALUES(0) UNION ALL SELECT n+1 FROM t WHERE n<3), u(b) AS (SELECT n FROM t UNION SELECT b+1 FROM u WHERE b<6) SELECT sum(b) FROM u") == 21
}

test "recursive ORDER BY prioritizes pending work and ties preserve insertion order" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    let r = db.query("WITH RECURSIVE t(n) AS (VALUES(1) UNION ALL SELECT n*2 FROM t WHERE n<8 UNION ALL SELECT n*2+1 FROM t WHERE n<8 ORDER BY 1 DESC LIMIT 6) SELECT n FROM t")
    assert(r.len() == 6,db.last_error())
    assert r.i64(0,0) == 1 && r.i64(1,0) == 3 && r.i64(2,0) == 7
    assert r.i64(3,0) == 15 && r.i64(4,0) == 14 && r.i64(5,0) == 6
    let fifo = db.query("WITH RECURSIVE t(n) AS (VALUES(1) UNION ALL SELECT n*2 FROM t WHERE n<4 UNION ALL SELECT n*2+1 FROM t WHERE n<4) SELECT * FROM t")
    assert fifo.len() == 7
    for i in 0..7 { assert fifo.i64(i,0) == i+1 }
    let ranked = db.query("WITH RECURSIVE t(n,rank) AS (VALUES('a',2),('b',2),('c',1) UNION ALL SELECT n||'!',0 AS priority FROM t WHERE length(n)=1 ORDER BY priority ASC) SELECT n FROM t")
    assert ranked.len() == 6 && ranked.str(0,0) == "c" && ranked.str(1,0) == "c!"
    assert ranked.str(2,0) == "a" && ranked.str(4,0) == "b"
}

test "invalid recursive references and malformed recursive terms leave no rows" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE t(n INTEGER)")
    let invalid = "SELECT n FROM c;SELECT n FROM c UNION ALL SELECT 1;SELECT 1 UNION ALL SELECT a.n FROM c a JOIN c b ON a.n=b.n;SELECT 1 UNION ALL SELECT n FROM c WHERE n IN (SELECT n FROM c);SELECT 1 UNION ALL SELECT * FROM (SELECT n FROM c);SELECT 1 UNION ALL SELECT sum(n) FROM c;SELECT 1 UNION ALL SELECT count(*) FROM c GROUP BY n;SELECT 1 UNION ALL SELECT n,2 FROM c;SELECT 1 INTERSECT SELECT n FROM c;SELECT 1 UNION SELECT n FROM c UNION ALL SELECT n FROM c;SELECT 1 UNION ALL SELECT n FROM c UNION ALL SELECT 1;SELECT 1 UNION ALL SELECT n FROM c ORDER BY 2;SELECT 1 UNION ALL SELECT n FROM c LIMIT 2.5;SELECT 1 UNION ALL SELECT n FROM c WHERE count(*)>0 LIMIT 2;SELECT 1 UNION ALL SELECT n FROM c LIMIT n;SELECT 1 UNION ALL SELECT n FROM c LIMIT NULL;SELECT 1 UNION ALL SELECT n FROM c LIMIT 'abc'".split(";")
    for body in invalid {
        let sql = "WITH RECURSIVE c(n) AS (" + body + ") INSERT INTO t SELECT * FROM c"
        assert(!db.exec(sql) && db.last_code() == SQLITE_ERROR,sql)
        assert db.row_count("t") == 0 && !db.has_table("c")
    }
    assert !db.exec("WITH RECURSIVE a(n) AS (SELECT n FROM b), b(n) AS (SELECT n FROM a) SELECT * FROM b")
    assert db.query_i64("WITH RECURSIVE c(n) AS (VALUES(42)) SELECT n FROM c") == 42
}

test "recursive joins traverse multiple blocks and compare binary edge keys" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE edges(a INTEGER,b INTEGER); WITH RECURSIVE q(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM q WHERE n<5000) INSERT INTO edges SELECT n,n+1 FROM q")
    assert db.query_i64("WITH RECURSIVE path(n) AS (VALUES(1) UNION SELECT b FROM path JOIN edges ON edges.a=path.n) SELECT count(*) FROM path") == 5001
    assert db.exec("DELETE FROM edges WHERE a=4096")
    assert db.query_i64("WITH RECURSIVE path(n) AS (VALUES(1) UNION SELECT b FROM edges JOIN path ON edges.a=path.n) SELECT max(n) FROM path") == 4096
    let binary = db.query("WITH RECURSIVE edges(a,b) AS (VALUES(x'610062',x'620001'),(x'610063',x'BAD0'),(x'620001',x'610062')), walk(n) AS (VALUES(x'610062') UNION SELECT b FROM walk JOIN edges ON a=n) SELECT hex(n) FROM walk")
    assert binary.len() == 2 && binary.str(0,0) == "610062" && binary.str(1,0) == "620001"
    let branch = db.query("WITH RECURSIVE e(a,b) AS (VALUES(1,3),(1,4)), path(n) AS (VALUES(1),(2) UNION ALL SELECT b FROM path LEFT JOIN e ON a=n WHERE n<3 LIMIT 4) SELECT n FROM path")
    assert branch.len() == 4 && branch.i64(2,0) == 3 && branch.i64(3,0) == 4
}

fn check_recursive_sql(mut db: Sqlite, cli: str, sql: str) {
    let r = db.query(sql)
    var args = StrVec.new()
    args.push(cli)
    args.push(":memory:")
    args.push(sql)
    let code = sys.exec_capture(args)
    assert((code == 0) == db.ok(),sql + " " + sys.last_stderr() + " " + db.last_error())
    if code != 0 { return }
    var buf = StringBuilder.new()
    for i in 0..r.len() {
        if i != 0 { buf.push_byte(10) }
        for j in 0..r.col_count() {
            if j != 0 { buf.push_byte(124) }
            if !r.is_null(i,j) { buf.push_str(r.str(i,j)) }
        }
    }
    assert(buf.finish() == str.trim(sys.last_stdout()),sql)
}

test "recursive results and diagnostics agree with the SQLite CLI when installed" {
    let cli = sys.find_in_path("sqlite3")
    if cli != "" {
        var db = Sqlite.open_memory()
        defer { db.close() }
        let cases = "WITH RECURSIVE a(n) AS (VALUES(1),(2) UNION ALL SELECT n+2 FROM a WHERE n<6 ORDER BY 1 DESC) SELECT n FROM a;
        WITH RECURSIVE roots(id) AS (VALUES(1)), edges(a,b) AS (VALUES(1,2),(1,3),(2,4),(4,1)), path(n) AS (SELECT id FROM roots UNION SELECT b FROM edges JOIN path ON path.n=edges.a) SELECT n FROM path ORDER BY n;
        WITH RECURSIVE a(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM a LIMIT 5 OFFSET 7) SELECT * FROM a;
        WITH a(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM a WHERE n<3 UNION ALL SELECT n+2 FROM a WHERE n<3) SELECT * FROM a;
        WITH RECURSIVE a(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM a WHERE n<(SELECT 3)) SELECT * FROM a;
        WITH RECURSIVE a(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM a) SELECT n FROM a WHERE n%4=0 LIMIT 5 OFFSET 2;
        WITH RECURSIVE a(n) AS (VALUES(x'6100'),(x'6101'),(x'6100'),('a'),(1),(1.0),(NULL),(NULL) UNION SELECT * FROM a) SELECT typeof(n),quote(n) FROM a;
        WITH RECURSIVE a(n) AS (VALUES(1) UNION ALL SELECT DISTINCT n+1 FROM a, (VALUES(1),(1)) WHERE n<3) SELECT * FROM a;
        WITH RECURSIVE a(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM a WHERE n<3) SELECT a.n,b.n FROM a JOIN a b ON a.n=b.n;
        WITH RECURSIVE a(n) AS (VALUES(1),(2) UNION ALL SELECT n+2 FROM a WHERE n<6 ORDER BY n+2 DESC) SELECT * FROM a;
        WITH RECURSIVE a(n) AS (SELECT 1 UNION ALL SELECT count(*) FROM a) SELECT * FROM a;
        WITH RECURSIVE a(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM a WHERE n<(SELECT n FROM a)) SELECT * FROM a;
        WITH RECURSIVE a(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM a LIMIT 'x') SELECT * FROM a".split(";")
        for sql in cases { check_recursive_sql(mut db,cli,sql) }
    }
}

test "recursive probes apply numeric and text affinity before hashing" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE ids(src INTEGER,dst TEXT); INSERT INTO ids VALUES(1,'2.0'),(2,'03'),(3,'done');
        CREATE TABLE names(src TEXT,dst INTEGER); INSERT INTO names VALUES('1',2),('2',3),('03',4)")
    let ints = db.query("WITH RECURSIVE t(n) AS (VALUES('01') UNION SELECT dst FROM t JOIN ids ON ids.src=t.n) SELECT n FROM t")
    assert(ints.len() == 4 && ints.str(3,0) == "done",db.last_error())
    let text = db.query("WITH RECURSIVE t(n) AS (VALUES(1) UNION SELECT dst FROM names JOIN t ON t.n=names.src) SELECT n FROM t")
    assert text.len() == 3 && text.i64(2,0) == 3
}
