use std.sqlite.{Sqlite,SQLITE_INT,SQLITE_TEXT}
use std.str
use std.sys

const JOIN_SETUP: str = "CREATE TABLE a(k INTEGER,v TEXT,a TEXT); CREATE TABLE b(k TEXT,v TEXT,b TEXT);
    CREATE TABLE c(k INTEGER,c TEXT); CREATE TABLE empty(k INTEGER,v TEXT,e TEXT);
    INSERT INTO a VALUES(1,'X','a1'),(1,'Y','a1y'),(2,'W','a2'),(NULL,'N','aN'),(5,NULL,'a5');
    INSERT INTO b VALUES('01','X','b1'),('1','X','b1x'),('3','W','b3'),(NULL,'N','bN'),('5',NULL,'b5');
    INSERT INTO c VALUES(3,'c3'),(4,'c4'),(1,'c1'),(NULL,'cN')"

fn join_db() -> Sqlite {
    var db = Sqlite.open_memory()
    assert(db.exec(JOIN_SETUP),db.last_error())
    db
}

test "RIGHT and FULL joins preserve unmatched rows, duplicates and NULL keys" {
    var db = join_db()
    defer { db.close() }
    let right = db.query("SELECT a.k,b.k,k,a,b FROM a RIGHT OUTER JOIN b USING(k) ORDER BY b,a")
    assert(right.len() == 7,db.last_error())
    assert right.i64(0,0) == 1 && right.str(0,1) == "01" && right.str(0,2) == "01"
    assert right.col_type(0,2) == SQLITE_TEXT && right.str(0,3) == "a1" && right.str(1,3) == "a1y"
    assert right.is_null(4,0) && right.str(4,2) == "3" && right.str(4,4) == "b3"
    assert right.is_null(6,0) && right.is_null(6,2) && right.str(6,4) == "bN"
    let full = db.query("SELECT a.k,b.k,k,a,b FROM a FULL OUTER JOIN b USING(k) ORDER BY b,a")
    assert full.len() == 9 && full.i64(0,0) == 2 && full.is_null(0,1)
    assert full.is_null(1,2) && full.str(1,3) == "aN" && full.str(8,4) == "bN"
    assert full.str(2,1) == "01" && full.i64(2,2) == 1 && full.col_type(2,2) == SQLITE_INT
    assert db.query_i64("SELECT count(*) FROM a FULL JOIN b ON a.k=b.k") == 9
    assert db.query_i64("SELECT count(*) FROM a FULL JOIN b USING(k) WHERE k IS NULL") == 2
    // Pin the mixed-affinity behavior of SQLite 3.54.1. Apple's 3.54.0
    // returns no row for this numeric comparison on the merged column.
    let matched = db.query("SELECT * FROM a FULL JOIN b USING(k) WHERE k=3")
    assert matched.len() == 1 && matched.str(0,0) == "3" && matched.is_null(0,1) && matched.is_null(0,2)
    assert matched.str(0,3) == "W" && matched.str(0,4) == "b3"
    assert db.query_i64("SELECT count(*) FROM a FULL JOIN b USING(k) WHERE k=3 AND k='03'") == 1
}

test "USING and NATURAL merge only unqualified columns and preserve column order" {
    var db = join_db()
    defer { db.close() }
    var st = db.prepare("SELECT * FROM a NATURAL FULL OUTER JOIN b ORDER BY a,b")
    assert st.col_count() == 4 && st.col_name(0) == "k" && st.col_name(1) == "v"
    assert st.col_name(2) == "a" && st.col_name(3) == "b"
    let rows = st.all()
    assert(rows.len() == 9 && rows.col_count() == 4,db.last_error())
    assert rows.str(0,0) == "3" && rows.str(0,1) == "W" && rows.is_null(0,2) && rows.str(0,3) == "b3"
    assert rows.str(3,2) == "a1" && rows.str(3,3) == "b1" && rows.str(4,3) == "b1x"
    assert db.query_i64("SELECT count(*) FROM a NATURAL JOIN b") == 2
    assert db.query_i64("SELECT count(*) FROM a JOIN b USING(V,k,k)") == 2
    assert db.query_i64("SELECT count(*) FROM a CROSS JOIN b USING(k)") == 5
    let qualified = db.query("SELECT l.*,r.*,k FROM a AS l FULL JOIN b AS r USING(k) ORDER BY a,b")
    assert qualified.col_count() == 7 && qualified.is_null(0,0) && qualified.str(0,3) == "3"
    assert qualified.str(0,6) == "3" && qualified.i64(2,0) == 1 && qualified.str(2,3) == "01"
    assert db.query_i64("SELECT count(*) FROM a NATURAL JOIN (SELECT 1 AS other UNION ALL SELECT 2)") == 10
}

test "right-preserving joins cover empty sources and arbitrary ON expressions" {
    var db = join_db()
    defer { db.close() }
    assert db.query_i64("SELECT count(*) FROM empty RIGHT JOIN b USING(k)") == 5
    assert db.query_i64("SELECT count(*) FROM a RIGHT JOIN empty USING(k)") == 0
    assert db.query_i64("SELECT count(*) FROM a FULL JOIN empty USING(k)") == 5
    assert db.query_i64("SELECT count(*) FROM empty l FULL JOIN empty r ON l.k=r.k") == 0
    assert db.query_i64("SELECT count(*) FROM a FULL JOIN b ON 0") == 10
    assert db.query_i64("SELECT count(*) FROM a RIGHT JOIN b ON 1") == 25
    assert db.query_i64("SELECT count(*) FROM a FULL JOIN b ON a.k<b.k") == 11
    assert db.query_i64("SELECT count(*) FROM a RIGHT JOIN b ON a.k=b.k AND a.v=b.v") == 5
    assert db.query_i64("SELECT count(*) FROM a LEFT JOIN b ON a.k=b.k WHERE b.k IS NULL") == 2
}

test "merged keys survive chained joins, subqueries, grouping and reusable views" {
    var db = join_db()
    defer { db.close() }
    let r = db.query("SELECT k,a.k,b.k,c.k,a,b,c FROM a FULL JOIN b USING(k) FULL JOIN c USING(k) ORDER BY a,b,c")
    assert(r.len() == 11,db.last_error())
    assert r.i64(0,0) == 4 && r.is_null(0,1) && r.is_null(0,2) && r.str(0,6) == "c4"
    assert r.str(2,0) == "3" && r.str(2,5) == "b3" && r.str(2,6) == "c3"
    assert db.query_i64("SELECT count(*) FROM a FULL JOIN b USING(k) JOIN c USING(k)") == 5
    assert db.query_i64("SELECT count(*) FROM (SELECT k,a FROM a ORDER BY a) l FULL JOIN (SELECT k,b FROM b ORDER BY b) r USING(k)") == 9
    assert db.query_i64("WITH l AS (SELECT * FROM a),r AS (SELECT * FROM b) SELECT count(*) FROM l FULL JOIN r USING(k)") == 9
    assert db.query_str("SELECT (SELECT k) FROM a FULL JOIN b USING(k) WHERE b='b3'") == "3"
    assert db.query_i64("SELECT count(*) FROM a FULL JOIN b USING(k) GROUP BY k HAVING k=1") == 4
    assert db.exec("CREATE VIEW pairs AS SELECT * FROM a FULL JOIN b USING(k)")
    assert db.query_i64("SELECT count(*) FROM pairs") == 9
    let image = db.to_bytes()
    var reopened = Sqlite.from_bytes(image)
    assert reopened.is_valid() && reopened.query_i64("SELECT count(*) FROM pairs WHERE k=3") == 1
    reopened.close()
}

test "join keys compare length-delimited BLOBs and composite values exactly" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    let rows = db.query("WITH l(k,b) AS (VALUES(1,x'610062'),(1,x'610063'),(NULL,x'00')),
        r(k,b) AS (VALUES(1.0,x'610062'),(1,x'610064'),(NULL,x'00'))
        SELECT hex(b),l.k,r.k FROM l FULL JOIN r USING(k,b) ORDER BY hex(b),l.k")
    assert(rows.len() == 5,db.last_error())
    assert rows.str(2,0) == "610062" && rows.i64(2,1) == 1 && rows.f64(2,2) == 1.0
    assert rows.str(3,0) == "610063" && rows.is_null(3,2)
    assert rows.str(4,0) == "610064" && rows.is_null(4,1)
    assert db.query_i64("WITH l(k) AS (VALUES(9007199254740993)),r(k) AS (VALUES(9007199254740992.0)) SELECT count(*) FROM l FULL JOIN r USING(k)") == 2
}

test "join constraints reject invalid, ambiguous and forward references" {
    var db = join_db()
    defer { db.close() }
    let bad = "SELECT * FROM a JOIN b USING(missing);SELECT * FROM a JOIN b USING(rowid);SELECT * FROM a JOIN b USING();
        SELECT * FROM a JOIN b USING(k,) ;SELECT * FROM a JOIN b USING(k) ON 1;SELECT * FROM a JOIN b ON 1 USING(k);
        SELECT * FROM a NATURAL JOIN b ON 1;SELECT * FROM a NATURAL RIGHT JOIN b USING(k);
        SELECT v FROM a FULL JOIN b USING(k);SELECT k FROM a JOIN b ON a.k=b.k;
        SELECT * FROM a JOIN b ON 1 RIGHT JOIN c USING(k);SELECT * FROM a OUTER JOIN b;
        SELECT * FROM a FULL JOIN b USING(k) JOIN c ON b.k=c.k;
        SELECT * FROM a LEFT JOIN b ON c.k=a.k JOIN c ON c.k=b.k;
        SELECT * FROM a RIGHT JOIN b ON c.k=a.k JOIN c ON c.k=b.k".split(";")
    for sql in bad { assert(!db.exec(sql),sql) }
    assert db.query_i64("SELECT count(*) FROM a JOIN b ON c.k=a.k JOIN c ON c.k=b.k") == 4
    assert db.query_i64("SELECT count(*) FROM a RIGHT JOIN b USING(k)") == 7
}

test "large outer joins track physical row positions across PAX blocks" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE a(k INTEGER); CREATE TABLE b(k INTEGER);
        WITH RECURSIVE x(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM x WHERE n<10000) INSERT INTO a SELECT n FROM x;
        INSERT INTO b SELECT k+5000 FROM a; DELETE FROM b WHERE k=9097; INSERT INTO b VALUES(NULL),(NULL)")
    var q = db.prepare("SELECT count(*),count(a.k),count(b.k),count(k) FROM a FULL JOIN b USING(k)")
    let r = q.all()
    assert(r.i64(0,0) == 15002 && r.i64(0,1) == 10000 && r.i64(0,2) == 9999 && r.i64(0,3) == 15000, db.last_error())
    assert db.exec("DELETE FROM a WHERE k<5001")
    assert q.reset().all().i64(0,0) == 10002
}

test "SQLite CLI agrees on join projections, NULL extension, recursion and errors" {
    let cli = sys.find_in_path("sqlite3")
    if cli != "" {
        var db = join_db()
        defer { db.close() }
        let calls = "SELECT * FROM a RIGHT OUTER JOIN b USING(k) ORDER BY a,b;
            SELECT a.k,b.k,k,typeof(k),a,b FROM a FULL JOIN b USING(k) ORDER BY b,a;
            SELECT * FROM a NATURAL FULL OUTER JOIN b ORDER BY a,b;
            SELECT * FROM a NATURAL LEFT JOIN b ORDER BY a,b;
            SELECT * FROM a FULL JOIN b USING(v,k) ORDER BY a,b;
            SELECT a.*,b.* FROM a FULL JOIN b ON a.k<b.k ORDER BY a,b;
            SELECT k,a.k,b.k,c.k,a,b,c FROM a FULL JOIN b USING(k) FULL JOIN c USING(k) ORDER BY a,b,c;
            SELECT * FROM (SELECT k,a FROM a) l FULL JOIN (SELECT k,b FROM b) r USING(k) ORDER BY a,b;
            SELECT * FROM empty RIGHT JOIN b USING(k) ORDER BY b;
            SELECT * FROM a FULL JOIN b USING(k) WHERE CAST(k AS INTEGER)=3;
            SELECT * FROM a JOIN b ON c.k=a.k JOIN c ON c.k=b.k ORDER BY a,b,c;
            WITH RECURSIVE walk(k) AS (VALUES(1) UNION SELECT k+1 FROM walk RIGHT JOIN a USING(k) WHERE k<5) SELECT k FROM walk;
            SELECT * FROM a NATURAL JOIN b USING(k);SELECT * FROM a JOIN b USING(unknown);
            SELECT v FROM a RIGHT JOIN b USING(k);SELECT * FROM a FULL JOIN b ON c.k=a.k JOIN c".split(";")
        for sql in calls {
            let r = db.query(sql)
            var cmd = StrVec.new()
            cmd.push(cli)
            cmd.push("-nullvalue")
            cmd.push("NULL")
            cmd.push(":memory:")
            cmd.push(JOIN_SETUP + ";" + sql)
            let status = sys.exec_capture(cmd)
            assert((status == 0) == db.ok(), sql + " " + db.last_error() + " " + sys.last_stderr())
            if status != 0 { continue }
            var text = StringBuilder.new()
            for i in 0..r.len() {
                if i > 0 { text.push_byte(10) }
                for j in 0..r.col_count() {
                    if j > 0 { text.push_byte(124) }
                    if r.is_null(i,j) { text.push_str("NULL") } else { text.push_str(r.str(i,j)) }
                }
            }
            assert(text.finish() == str.trim(sys.last_stdout()),sql)
        }
    }
}
