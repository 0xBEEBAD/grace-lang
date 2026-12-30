use std.sqlite.{Sqlite,SQLITE_INT,SQLITE_REAL,SQLITE_BLOB}
use std.str
use std.sys
use std.enc

const WIN_SETUP: str = "CREATE TABLE t(id INTEGER PRIMARY KEY,g TEXT,x INTEGER,s TEXT);
    INSERT INTO t VALUES(1,'B',30,'one'),(2,'A',20,'two'),(3,'A',40,'three'),(4,'B',20,'four'),
    (5,'A',20,'five'),(6,'B',NULL,'six'),(7,'B',20,'seven'),(8,'A',10,'eight'),
    (9,'A',NULL,'nine'),(10,'A',-5,NULL)"

fn window_db() -> Sqlite {
    var db = Sqlite.open_memory()
    assert(db.exec(WIN_SETUP),db.last_error())
    db
}

test "ranking partitions restore original rows for final sorting and use peer boundaries" {
    var db = window_db()
    defer { db.close() }
    let r = db.query("SELECT id,row_number() OVER w,rank() OVER w,dense_rank() OVER w,
        percent_rank() OVER w,cume_dist() OVER w,ntile(3) OVER w
        FROM t WINDOW w AS (PARTITION BY g ORDER BY x NULLS LAST) ORDER BY id")
    assert(r.len() == 10 && r.col_count() == 7,db.last_error())
    assert r.i64(0,1) == 3 && r.i64(0,2) == 3 && r.i64(0,3) == 2
    assert r.i64(1,1) == 3 && r.i64(1,2) == 3 && r.i64(1,3) == 3
    assert r.i64(4,1) == 4 && r.i64(4,2) == 3 && r.i64(4,3) == 3
    assert r.f64(4,4) == 0.4 && r.f64(4,5) == 4.0/6.0 && r.i64(4,6) == 2
    assert r.i64(5,1) == 4 && r.i64(5,2) == 4 && r.i64(5,3) == 3
    assert r.i64(6,1) == 2 && r.i64(6,2) == 1 && r.i64(6,3) == 1
    assert r.i64(9,1) == 1 && r.f64(9,4) == 0.0
    assert db.query_i64("SELECT ntile(100) OVER ()") == 1
    assert db.query_i64("SELECT count(*) OVER () FROM t WHERE id<4 LIMIT 1") == 3
    assert db.query("SELECT row_number() OVER () FROM t WHERE 0").len() == 0 && db.ok()
}

test "lag and lead preserve NULL and binary values and reuse bound offsets" {
    var db = window_db()
    defer { db.close() }
    var q = db.prepare("SELECT id,lag(x,:off,?) OVER w,lead(x,:off,?) OVER w,coalesce(lag(s) OVER w,'first')
        FROM t WINDOW w AS (PARTITION BY g ORDER BY id ROWS CURRENT ROW) ORDER BY id")
    assert q.is_valid() && q.param_count() == 3
    let r = q.arg_i64(1).arg_i64(-1).arg_i64(-2).all()
    assert(r.len() == 10,db.last_error())
    assert r.i64(0,1) == -1 && r.i64(0,2) == 20 && r.str(0,3) == "first"
    assert r.i64(3,1) == 30 && r.is_null(3,2) && r.str(3,3) == "one"
    assert r.is_null(6,1) && r.i64(6,2) == -2 && r.str(6,3) == "six"
    let reverse = q.reset().arg_i64(-1).arg_i64(7).arg_i64(8).all()
    assert reverse.i64(0,1) == 20 && reverse.i64(0,2) == 8 && reverse.is_null(3,1)
    let same = q.reset().arg_i64(0).arg_null().arg_null().all()
    assert same.i64(0,1) == 30 && same.i64(0,2) == 30 && same.is_null(5,2)
    let binary = db.query("WITH v(b) AS (VALUES(x'610062'),(x'610063'),(NULL)) SELECT lag(b,1,x'00') OVER (),lead(b) OVER () FROM v")
    assert binary.col_type(1,0) == SQLITE_BLOB && binary.bytes(1,0).eq(enc.hex_decode("610062"))
    assert binary.bytes(0,1).eq(enc.hex_decode("610063")) && binary.is_null(1,1)
}

test "default RANGE aggregates peers while ROWS counts individual positions" {
    var db = window_db()
    defer { db.close() }
    let r = db.query("SELECT id,sum(x) OVER w,count(*) OVER w,count(x) OVER w,
        sum(x) OVER (w ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW),
        min(x) OVER (w ROWS 1 PRECEDING),max(x) OVER (w ROWS 1 PRECEDING)
        FROM t WHERE g='B' WINDOW w AS (ORDER BY x) ORDER BY id")
    assert(r.len() == 4,db.last_error())
    assert r.i64(0,1) == 70 && r.i64(0,2) == 4 && r.i64(0,3) == 3 && r.i64(0,5) == 20 && r.i64(0,6) == 30
    assert r.i64(1,1) == 40 && r.i64(1,2) == 3 && r.i64(1,3) == 2 && r.i64(1,4) == 20
    assert r.is_null(2,1) && r.i64(2,2) == 1 && r.i64(2,3) == 0 && r.is_null(2,5)
    assert r.i64(3,4) == 40 && r.i64(3,5) == 20
    let empty = db.query("SELECT sum(x) OVER w,count(*) OVER w,avg(x) OVER w,total(x) OVER w
        FROM t WINDOW w AS (ORDER BY id ROWS BETWEEN 2 FOLLOWING AND 1 FOLLOWING)")
    assert empty.len() == 10 && empty.is_null(0,0) && empty.i64(0,1) == 0 && empty.is_null(0,2)
    assert empty.col_type(0,3) == SQLITE_REAL && empty.f64(0,3) == 0.0
}

test "sliding frames accept parameters and reject negative or fractional ROWS bounds" {
    var db = window_db()
    defer { db.close() }
    var q = db.prepare("SELECT sum(x) OVER w,count(x) OVER w,min(x) OVER w,max(x) OVER w,avg(x) OVER w
        FROM t WINDOW w AS (ORDER BY id ROWS BETWEEN ? PRECEDING AND ? FOLLOWING) ORDER BY id")
    assert(q.is_valid() && q.param_count() == 2,q.last_error())
    let r = q.arg_i64(1).arg_i64(1).all()
    assert r.i64(0,0) == 50 && r.i64(1,0) == 90 && r.f64(1,4) == 30.0
    assert r.col_type(1,0) == SQLITE_INT && r.i64(5,1) == 2 && r.i64(7,2) == 10 && r.i64(7,3) == 20
    assert !q.reset().arg_i64(-1).arg_i64(1).run()
    assert !q.reset().arg_f64(1.25).arg_i64(1).run()
    let again = q.reset().arg_i64(0).arg_i64(0).all()
    assert again.len() == 10 && again.i64(0,0) == 30 && again.is_null(5,0)
    let wide = q.reset().arg_i64(9223372036854775807).arg_i64(9223372036854775807).all()
    assert wide.i64(0,0) == 155 && wide.i64(9,0) == 155
}

test "GROUPS and numeric RANGE support exclusions and frame-relative value functions" {
    var db = window_db()
    defer { db.close() }
    let r = db.query("SELECT id,first_value(s) OVER w,last_value(s) OVER w,nth_value(s,2) OVER w,
        group_concat(s,'|') OVER w FROM t WHERE g='B'
        WINDOW w AS (ORDER BY x GROUPS BETWEEN 1 PRECEDING AND CURRENT ROW EXCLUDE TIES) ORDER BY id")
    assert(r.len() == 4, db.last_error())
    assert r.str(0,1) == "four" && r.str(0,2) == "one" && r.str(0,3) == "seven"
    assert r.str(0,4) == "four|seven|one" && r.str(1,4) == "six|four" && r.str(3,4) == "six|seven"
    let range = db.query("SELECT id,sum(x) FILTER(WHERE x>0) OVER w,count(*) OVER w
        FROM t WINDOW w AS (ORDER BY x DESC RANGE BETWEEN 10 PRECEDING AND 5.5 FOLLOWING EXCLUDE GROUP) ORDER BY id")
    assert range.len() == 10 && range.i64(0,1) == 40 && range.i64(0,2) == 1
    assert range.i64(1,1) == 30 && range.is_null(2,1) && range.i64(5,2) == 0
    assert db.query_i64("SELECT sum(x) FILTER (WHERE x>20) FROM t") == 70
}

test "window placement follows HAVING and precedes final ORDER BY and LIMIT" {
    var db = window_db()
    defer { db.close() }
    let r = db.query("SELECT g,count(*),sum(count(*)) OVER (),row_number() OVER (ORDER BY count(*) DESC)
        FROM t GROUP BY g HAVING count(*)>0 ORDER BY sum(count(*)) OVER (),g")
    assert(r.len() == 2 && r.str(0,0) == "A",db.last_error())
    assert r.i64(0,1) == 6 && r.i64(0,2) == 10 && r.i64(0,3) == 1 && r.i64(1,3) == 2
    let only = db.query("SELECT g,rank() OVER (ORDER BY sum(x)),sum(count(*)) OVER () FROM t GROUP BY g HAVING count(*)>5")
    assert only.len() == 1 && only.str(0,0) == "A" && only.i64(0,1) == 1 && only.i64(0,2) == 6
    let sorted = db.query("SELECT id FROM t ORDER BY row_number() OVER (ORDER BY id DESC) LIMIT 2")
    assert sorted.i64(0,0) == 10 && sorted.i64(1,0) == 9
    assert db.query_i64("SELECT count(*) FROM (SELECT row_number() OVER (PARTITION BY g ORDER BY x) AS rn FROM t) WHERE rn<=2") == 4
}

test "window misuse, bad frames, and unknown definitions are explicit errors" {
    var db = window_db()
    defer { db.close() }
    let bad = "row_number();rank(1) OVER ();lead() OVER ();lag(x,1,0,1) OVER ();sum(distinct x) OVER ();abs(x) OVER ();
        lag(x) FILTER(WHERE x>1) OVER ();rank() OVER unknown_window;sum(x) OVER (RANGE 1 PRECEDING);
        sum(x) OVER (ORDER BY id ROWS BETWEEN CURRENT ROW AND 1 PRECEDING);
        sum(x) OVER (ROWS x PRECEDING);nth_value(x,0) OVER ();ntile(0) OVER ();sum(row_number() OVER ());
        row_number() OVER (ORDER BY rank() OVER ())".split(";")
    for expr in bad { assert(!db.exec("SELECT " + expr + " FROM t"),expr) }
    assert !db.exec("SELECT id FROM t WHERE row_number() OVER ()<2")
    assert !db.exec("SELECT rank() OVER (w ORDER BY id) FROM t WINDOW w AS (ORDER BY x)")
    assert !db.exec("SELECT sum(x) OVER (w) FROM t WINDOW w AS (ROWS 1 PRECEDING)")
    assert !db.exec("WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT row_number() OVER () FROM c LIMIT 3) SELECT n FROM c")
    assert db.query_i64("SELECT row_number() OVER ()") == 1 && db.ok()
}

test "multiple moving aggregates keep correct values across large PAX blocks" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE readings(id INTEGER PRIMARY KEY,owner,amount);
        WITH RECURSIVE ids(id) AS (VALUES(1) UNION ALL SELECT id+1 FROM ids WHERE id<10000)
        INSERT INTO readings SELECT id,id%20,(id*71)%1000 FROM ids")
    let r = db.query("SELECT sum(rn),sum(running),sum(smallest) FROM
        (SELECT row_number() OVER w AS rn,sum(amount) OVER w AS running,min(amount) OVER w AS smallest
        FROM readings WINDOW w AS (PARTITION BY owner ORDER BY id ROWS BETWEEN 49 PRECEDING AND CURRENT ROW))")
    assert(r.i64(0,0) == 2505000 && r.i64(0,1) == 237529250 && r.i64(0,2) == 135560,db.last_error())
}

fn window_compare(mut db: Sqlite, cli: str, sql: str) {
    let r = db.query(sql)
    var cmd = StrVec.new()
    cmd.push(cli)
    cmd.push("-nullvalue")
    cmd.push("NULL")
    cmd.push(":memory:")
    cmd.push(WIN_SETUP + ";" + sql)
    let status = sys.exec_capture(cmd)
    assert((status == 0) == db.ok(),sql + " " + db.last_error() + " " + sys.last_stderr())
    if status != 0 { return }
    var buf = StringBuilder.new()
    for i in 0..r.len() {
        if i > 0 { buf.push_byte(10) }
        for j in 0..r.col_count() {
            if j > 0 { buf.push_byte(124) }
            if r.is_null(i,j) { buf.push_str("NULL") } else { buf.push_str(r.str(i,j)) }
        }
    }
    assert(buf.finish() == str.trim(sys.last_stdout()),sql)
}

test "window frames and diagnostics agree with the SQLite CLI when installed" {
    let cli = sys.find_in_path("sqlite3")
    if cli != "" {
        var db = window_db()
        defer { db.close() }
        let frames = "ROWS 2 PRECEDING;ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING;
            GROUPS BETWEEN 1 PRECEDING AND 1 FOLLOWING EXCLUDE TIES;
            RANGE BETWEEN 15 PRECEDING AND 5 FOLLOWING;RANGE BETWEEN 1.25 PRECEDING AND 2.5 FOLLOWING EXCLUDE GROUP;
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW EXCLUDE CURRENT ROW".split(";")
        for frame in frames {
            for order in "x ASC NULLS LAST;x DESC NULLS FIRST".split(";") {
                window_compare(mut db,cli,"SELECT id,min(x) OVER w,max(x) OVER w,count(*) OVER w,sum(x) OVER w,
                    first_value(s) OVER w,last_value(s) OVER w,nth_value(s,2) OVER w,group_concat(s) OVER w
                    FROM t WINDOW w AS (PARTITION BY g ORDER BY " + order + " " + frame + ") ORDER BY id")
            }
        }
        let other = "SELECT id,row_number() OVER w,rank() OVER w,dense_rank() OVER w,ntile(3) OVER w,lag(x,2,99) OVER w,lead(s) OVER w FROM t WINDOW w AS (PARTITION BY g ORDER BY x) ORDER BY id;
            SELECT id,printf('%.6f',percent_rank() OVER w),printf('%.6f',cume_dist() OVER w) FROM t WINDOW w AS (PARTITION BY g ORDER BY x) ORDER BY id;
            SELECT id,row_number() OVER (ORDER BY x),rank() OVER (ORDER BY id DESC) FROM t;
            SELECT id,rank() OVER w,sum(x) OVER (w ROWS 1 PRECEDING) FROM t WINDOW w AS (ORDER BY x) ORDER BY id;
            SELECT g,count(*),sum(count(*)) OVER () FROM t GROUP BY g HAVING count(*)>0 ORDER BY sum(count(*)) OVER (),g;
            SELECT id FROM t ORDER BY row_number() OVER (ORDER BY id DESC) LIMIT 2;
            SELECT sum(x) OVER (ORDER BY id ROWS -1 PRECEDING) FROM t;
            SELECT count(DISTINCT x) OVER () FROM t".split(";")
        for sql in other { window_compare(mut db,cli,sql) }
    }
}
