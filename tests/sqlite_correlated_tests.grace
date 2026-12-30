use std.sqlite.{Sqlite}
use std.str
use std.sys

fn correlation_fixture() -> Sqlite {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE people(id INTEGER PRIMARY KEY,name TEXT);
        INSERT INTO people VALUES(1,'Ana'),(2,'Ben'),(3,'Cal');
        CREATE TABLE notes(owner INTEGER,body TEXT);
        INSERT INTO notes VALUES(1,'red'),(1,'blue'),(2,'green'),(NULL,'missing')")
    db
}

test "correlated scalar, EXISTS and IN bind the current row and reset together" {
    var db = correlation_fixture()
    defer { db.close() }
    var q = db.prepare("SELECT p.id,(SELECT count(*) FROM notes n WHERE n.owner=p.id AND n.body<>:skip),
        (SELECT n.body FROM notes n WHERE n.owner=p.id ORDER BY n.body LIMIT 1),
        EXISTS(SELECT 1 FROM notes n WHERE n.owner=p.id AND n.body<>:skip),
        p.id IN (SELECT n.owner FROM notes n WHERE n.owner<=p.id), (SELECT p.name||?)
        FROM people p ORDER BY p.id")
    assert(q.is_valid() && q.param_count() == 2, q.last_error())
    let r = q.arg_str("green").arg_str("!").all()
    assert(r.len() == 3 && r.col_count() == 6,db.last_error())
    assert r.i64(0,1) == 2 && r.str(0,2) == "blue" && r.i64(0,3) == 1 && r.i64(0,4) == 1
    assert r.i64(1,1) == 0 && r.str(1,2) == "green" && r.i64(1,3) == 0 && r.i64(1,4) == 1
    assert r.i64(2,1) == 0 && r.is_null(2,2) && r.i64(2,3) == 0 && r.i64(2,4) == 0 && r.str(2,5) == "Cal!"
    assert db.exec("INSERT INTO notes VALUES(3,'pink')")
    let s = q.reset().bind_named_str("skip","blue").bind_str(2,"?").all()
    assert s.i64(0,1) == 1 && s.i64(1,1) == 1 && s.i64(2,1) == 1
    assert s.str(2,2) == "pink" && s.str(2,5) == "Cal?" && r.str(2,5) == "Cal!"
}

test "nested queries resolve the nearest binding and carry dependencies through grandchildren" {
    var db = correlation_fixture()
    defer { db.close() }
    let r = db.query("SELECT p.id,(SELECT (SELECT p.name||n.body) FROM notes n WHERE n.owner=p.id),
        (SELECT count(*) FROM notes n WHERE EXISTS(SELECT 1 WHERE n.owner=p.id)),
        (SELECT (SELECT p.id FROM notes LIMIT 1)),(SELECT name FROM people p WHERE p.id=1)
        FROM people p ORDER BY p.id")
    assert(r.len() == 3,db.last_error())
    assert r.str(0,1) == "Anared" && r.str(1,1) == "Bengreen" && r.is_null(2,1)
    assert r.i64(0,2) == 2 && r.i64(1,2) == 1 && r.i64(2,2) == 0
    for i in 0..3 { assert r.i64(i,3) == i+1 && r.str(i,4) == "Ana" }
    assert !db.exec("SELECT p.id,(SELECT owner FROM notes a,notes b) FROM people p")
    assert db.last_error().contains("ambiguous")
    assert !db.exec("SELECT * FROM people p,(SELECT p.id AS k)")
    assert !db.exec("SELECT p.id,(SELECT bad.id FROM notes) FROM people p")
    assert !db.exec("SELECT p.id,(SELECT owner,body FROM notes WHERE owner=p.id) FROM people p")
    assert !db.exec("SELECT p.id FROM people p WHERE p.id IN (SELECT owner,body FROM notes WHERE owner=p.id)")
}

test "correlated CTEs and derived tables inherit the definition's outer scope" {
    var db = correlation_fixture()
    defer { db.close() }
    let r = db.query("SELECT p.id,
        (WITH c(k) AS (SELECT p.id) SELECT (SELECT k FROM c) FROM people p LIMIT 1),
        (SELECT k FROM (SELECT p.id+1 AS k)),
        (WITH RECURSIVE seq(n) AS (VALUES(p.id) UNION ALL SELECT n+1 FROM seq WHERE n<4) SELECT sum(n) FROM seq),
        (SELECT 1 WHERE p.id>1 UNION ALL SELECT 2 WHERE p.id<3 ORDER BY 1 DESC LIMIT 1)
        FROM people p ORDER BY p.id")
    assert(r.len() == 3, db.last_error())
    for i in 0..3 { assert r.i64(i,1) == i+1 && r.i64(i,2) == i+2 }
    assert r.i64(0,3) == 10 && r.i64(1,3) == 9 && r.i64(2,3) == 7
    assert r.i64(0,4) == 2 && r.i64(1,4) == 2 && r.i64(2,4) == 1
    assert !db.exec("WITH c(n) AS (SELECT p.id) SELECT (SELECT n FROM c) FROM people p")
    assert db.exec("CREATE VIEW people_counts AS SELECT p.id,(SELECT count(*) FROM notes WHERE owner=p.id) AS n FROM people p")
    assert db.query_i64("SELECT sum(n) FROM people_counts") == 3
}

test "uncorrelated expressions cache once and correlated cursors evaluate independently" {
    var db = correlation_fixture()
    defer { db.close() }
    var st = db.prepare("SELECT p.id,(SELECT randomblob(16)),(SELECT randomblob(16) WHERE p.id>0),
        (WITH c AS (SELECT p.id AS k,randomblob(16) AS tag)
        SELECT (a.tag=b.tag)+a.k FROM c a JOIN c b ON a.k=b.k)
        FROM people p")
    let r = st.all()
    assert(r.len() == 3,db.last_error())
    assert r.bytes(0,1).eq(r.bytes(1,1)) && r.bytes(0,1).eq(r.bytes(2,1))
    assert !r.bytes(0,2).eq(r.bytes(1,2)) && !r.bytes(0,2).eq(r.bytes(2,2))
    for i in 0..3 { assert r.i64(i,3) == i+1 }
    let s = st.reset().all()
    assert !s.bytes(0,1).eq(r.bytes(0,1)) && s.bytes(0,1).eq(s.bytes(2,1))
}

test "EXISTS skips unused projections and scalar subqueries stop at the first match" {
    var db = correlation_fixture()
    defer { db.close() }
    let r = db.query("SELECT p.id, EXISTS(SELECT abs(-9223372036854775808) FROM notes WHERE owner=p.id),
        EXISTS(SELECT count(*) FROM notes WHERE owner=p.id),
        EXISTS(SELECT 1 FROM notes WHERE owner=p.id LIMIT 1 OFFSET 1),
        (SELECT CASE WHEN body='blue' THEN abs(-9223372036854775808) ELSE body END FROM notes WHERE owner=p.id)
        FROM people p")
    assert(r.len() == 3, db.last_error())
    assert r.i64(0,1) == 1 && r.i64(1,1) == 1 && r.i64(2,1) == 0 && r.i64(2,2) == 1
    assert r.i64(0,3) == 1 && r.i64(1,3) == 0 && r.str(0,4) == "red" && r.is_null(2,4)
    assert !db.exec("SELECT EXISTS(SELECT badcol FROM notes WHERE owner=p.id) FROM people p")
}

test "correlated virtual rows preserve BLOBs, storage affinity and null-extended joins" {
    var db = correlation_fixture()
    defer { db.close() }
    let r = db.query("WITH v(id,b) AS (VALUES(1,x'610062'),(2,x'610063'),(3,NULL))
        SELECT id,(SELECT hex(v.b)),(SELECT v.b), '1' IN (SELECT owner FROM notes WHERE owner=v.id),
        '1'=(SELECT owner FROM notes WHERE owner=v.id),
        v.id NOT IN (SELECT owner FROM notes WHERE owner=v.id OR owner IS NULL)
        FROM v ORDER BY id")
    assert(r.len() == 3,db.last_error())
    assert r.str(0,1) == "610062" && r.str(1,1) == "610063" && r.is_null(2,2)
    assert r.i64(0,3) == 1 && r.i64(1,3) == 0 && r.i64(0,4) == 1 && r.is_null(2,4)
    assert r.i64(0,5) == 0 && r.is_null(2,5)
    let joined = db.query("SELECT p.id,(SELECT n.body),(SELECT p.rowid) FROM people p LEFT JOIN notes n ON n.owner=p.id ORDER BY p.id")
    assert joined.len() == 4 && joined.is_null(3,1) && joined.i64(3,2) == 3
}

test "correlated mutations use the current target row and return detached values" {
    var db = correlation_fixture()
    defer { db.close() }
    let updated = db.query("UPDATE people AS p SET name=(SELECT body FROM notes WHERE owner=p.id ORDER BY body LIMIT 1)
        WHERE EXISTS(SELECT 1 FROM notes WHERE owner=p.id) RETURNING id,name")
    assert(updated.len() == 2,db.last_error())
    assert updated.str(0,1) == "blue" && updated.str(1,1) == "green"
    assert db.exec("DELETE FROM people WHERE NOT EXISTS(SELECT 1 FROM notes WHERE owner=people.id)")
    assert db.row_count("people") == 2
    let inserted = db.query("INSERT INTO people VALUES(4,'Dee') RETURNING id,(SELECT count(*) FROM notes WHERE owner=people.id)")
    assert inserted.len() == 1 && inserted.i64(0,0) == 4 && inserted.i64(0,1) == 0
    assert updated.str(0,1) == "blue"
}

test "repeated equality scans handle multi-block input, sparse rows and mixed affinity" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE a(x INTEGER); CREATE TABLE b(y INTEGER); CREATE TABLE c(z TEXT);
        WITH RECURSIVE seq(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM seq WHERE n<9000) INSERT INTO a SELECT n FROM seq;
        INSERT INTO b SELECT x FROM a WHERE x%2=0; DELETE FROM b WHERE y=8192; INSERT INTO c VALUES('0002')")
    let r = db.query("SELECT sum(EXISTS(SELECT 1 FROM b WHERE b.y=a.x)),sum((SELECT count(*) FROM b WHERE b.y=a.x)) FROM a")
    assert(r.len() == 1 && r.i64(0,0) == 4499 && r.i64(0,1) == 4499,db.last_error())
    assert db.query_i64("SELECT x FROM a WHERE EXISTS(SELECT 1 FROM c WHERE c.z=a.x)") == 2
}

test "nested query output and errors agree with SQLite CLI when available" {
    let cli = sys.find_in_path("sqlite3")
    if cli != "" {
        var db = correlation_fixture()
        defer { db.close() }
        let fixture = "CREATE TABLE people(id INTEGER PRIMARY KEY,name TEXT); INSERT INTO people VALUES(1,'Ana'),(2,'Ben'),(3,'Cal');
            CREATE TABLE notes(owner INTEGER,body TEXT); INSERT INTO notes VALUES(1,'red'),(1,'blue'),(2,'green'),(NULL,'missing');"
        let calls = "SELECT p.id,(SELECT count(*) FROM notes WHERE owner=p.id),(SELECT body FROM notes WHERE owner=p.id ORDER BY body LIMIT 1) FROM people p;
            SELECT p.id,EXISTS(SELECT abs(-9223372036854775808) FROM notes WHERE owner=p.id),p.id IN (SELECT owner FROM notes WHERE owner<=p.id) FROM people p;
            SELECT p.id,(SELECT (SELECT p.name||n.body) FROM notes n WHERE p.id=n.owner) FROM people p;
            SELECT p.id,(SELECT count(*) FROM notes n WHERE EXISTS(SELECT 1 WHERE n.owner=p.id)) FROM people p;
            SELECT p.id,(WITH c(k) AS (VALUES(p.id)) SELECT k+(SELECT k FROM c) FROM c) FROM people p;
            SELECT p.id,(SELECT k FROM (SELECT p.id AS k)) FROM people p;
            SELECT p.id,(SELECT p.id UNION SELECT p.id+1 ORDER BY 1 DESC) FROM people p;
            SELECT p.id,EXISTS(SELECT 1 FROM notes n WHERE n.owner=p.id LIMIT 1 OFFSET 1) FROM people p;
            SELECT p.id,(SELECT sum(n.owner+p.id) FROM notes n WHERE n.owner=p.id) FROM people p;
            SELECT p.id FROM people p WHERE p.id NOT IN (SELECT owner FROM notes WHERE owner=p.id OR owner IS NULL);
            SELECT p.id,(SELECT p.name FROM notes p LIMIT 1) FROM people p;
            SELECT p.id,(SELECT owner FROM notes a,notes b) FROM people p;
            SELECT * FROM people p,(SELECT p.id);
            SELECT (SELECT bad FROM notes) FROM people WHERE 0;
            SELECT EXISTS(SELECT unknown FROM notes) FROM people WHERE 0;
            SELECT id IN (SELECT missing FROM notes) FROM people WHERE 0;
            SELECT (SELECT abs(-9223372036854775808)) FROM people WHERE 0;
            SELECT EXISTS(SELECT abs(-9223372036854775808) UNION ALL SELECT 2);
            INSERT INTO people VALUES(4,'new') ON CONFLICT(id) DO UPDATE SET name=(SELECT excluded.bad);
            INSERT INTO people VALUES(1,'new'),(2,'next') ON CONFLICT(id) DO UPDATE SET name=(SELECT excluded.name||':'||people.name||':'||body FROM notes WHERE owner=excluded.id ORDER BY body LIMIT 1) WHERE EXISTS(SELECT 1 FROM notes WHERE owner=excluded.id) RETURNING id,name".split(";")
        for sql in calls {
            let rows = db.query(sql)
            var argv = StrVec.new()
            argv.push(cli)
            argv.push("-nullvalue")
            argv.push("NULL")
            argv.push(":memory:")
            argv.push(fixture + sql)
            let code = sys.exec_capture(argv)
            assert((code == 0) == db.ok(),sql + " " + db.last_error())
            if code != 0 { continue }
            var text = StringBuilder.new()
            for i in 0..rows.len() {
                if i > 0 { text.push_byte(10) }
                for j in 0..rows.col_count() {
                    if j > 0 { text.push_byte(124) }
                    if rows.is_null(i,j) { text.push_str("NULL") } else { text.push_str(rows.str(i,j)) }
                }
            }
            assert(text.finish() == str.trim(sys.last_stdout()),sql)
        }
    }
}

test "correlated lookup conversion works in both comparison directions" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE a(x INTEGER); INSERT INTO a VALUES(1),(2),(3); CREATE TABLE b(y TEXT); INSERT INTO b VALUES('01'),('1.0'),(' 2e0 '),('3x'),(NULL)")
    let nums = db.query("SELECT x,(SELECT count(*) FROM b WHERE b.y=a.x) FROM a ORDER BY x")
    assert nums.len() == 3 && nums.i64(0,1) == 2 && nums.i64(1,1) == 1 && nums.i64(2,1) == 0
    let texts = db.query("SELECT y,EXISTS(SELECT 1 FROM a WHERE a.x=b.y) FROM b ORDER BY rowid")
    assert texts.len() == 5 && texts.i64(0,1) == 1 && texts.i64(1,1) == 1 && texts.i64(2,1) == 1
    assert texts.i64(3,1) == 0 && texts.i64(4,1) == 0
}

test "nested columns and widths bind before an empty outer scan without evaluating expressions" {
    var db = correlation_fixture()
    defer { db.close() }
    assert db.exec("CREATE TABLE no_rows(id INTEGER PRIMARY KEY)")
    let bad = "SELECT (SELECT missing FROM notes) FROM no_rows;
        SELECT EXISTS(SELECT bad FROM notes WHERE owner=p.id) FROM people p WHERE 0;
        SELECT id IN (SELECT unknown FROM notes) FROM no_rows;
        SELECT (SELECT (SELECT unknown)) FROM no_rows;
        SELECT (SELECT 1 UNION ALL SELECT missing FROM notes) FROM no_rows;
        SELECT (SELECT * FROM (SELECT unknown FROM notes)) FROM no_rows;
        SELECT (WITH c AS (SELECT unknown FROM notes) SELECT * FROM c) FROM no_rows;
        SELECT (SELECT owner,body FROM notes) FROM no_rows;
        SELECT (SELECT owner FROM missing_table) FROM no_rows;
        UPDATE no_rows SET id=(SELECT bad FROM notes);
        DELETE FROM no_rows WHERE EXISTS(SELECT bad FROM notes)".split(";")
    for sql in bad { assert(!db.exec(sql),sql) }
    assert db.exec("SELECT (SELECT p.id),EXISTS(SELECT p.id,n.body FROM notes n) FROM no_rows p")
    assert db.exec("SELECT (SELECT abs(-9223372036854775808) FROM notes) FROM no_rows")
    assert db.query_i64("SELECT EXISTS(SELECT abs(-9223372036854775808),1 FROM notes)") == 1
    assert db.query_i64("SELECT EXISTS(SELECT abs(-9223372036854775808) UNION ALL SELECT 2)") == 1
    assert db.query_i64("SELECT EXISTS(WITH RECURSIVE q(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM q WHERE n<3) SELECT abs(-9223372036854775808) FROM q LIMIT 1)") == 1
    assert db.query_i64("SELECT EXISTS(SELECT 1 WHERE 0)") == 0 && db.ok()
}

test "UPSERT subqueries see the proposed and existing rows only inside DO UPDATE" {
    var db = correlation_fixture()
    defer { db.close() }
    var update = db.prepare("INSERT INTO people VALUES(1,?),(2,?),(3,?) ON CONFLICT(id) DO UPDATE
        SET name=(SELECT (SELECT excluded.name||':'||people.name||':'||n.body) FROM notes n
            WHERE n.owner=excluded.id ORDER BY n.body LIMIT 1)
        WHERE EXISTS(SELECT 1 FROM notes WHERE owner=excluded.rowid) RETURNING id,name")
    let changed = update.arg_str("A").arg_str("B").arg_str("C").all()
    assert(changed.len() == 2,db.last_error())
    assert changed.str(0,1) == "A:Ana:blue" && changed.str(1,1) == "B:Ben:green"
    assert db.query_str("SELECT name FROM people WHERE id=3") == "Cal"
    let again = update.reset().arg_str("1").arg_str("2").arg_str("3").all()
    assert again.str(0,1) == "1:A:Ana:blue:blue" && again.str(1,1) == "2:B:Ben:green:green"
    assert changed.str(0,1) == "A:Ana:blue"
    assert db.exec("INSERT INTO people VALUES(1,'candidate') ON CONFLICT(id) DO UPDATE SET name=(SELECT excluded.name FROM (SELECT 'local' AS name) AS excluded)")
    assert db.query_str("SELECT name FROM people WHERE id=1") == "local"
    assert !db.exec("INSERT INTO people VALUES(4,'new') ON CONFLICT(id) DO UPDATE SET name=(SELECT excluded.missing)")
    assert !db.exec("INSERT INTO people VALUES(4,'new') RETURNING (SELECT excluded.name)")
    assert !db.exec("INSERT INTO people VALUES(4,(SELECT excluded.name))")
    assert db.row_count("people") == 3
    assert db.exec("CREATE TABLE codes(k TEXT UNIQUE,n INTEGER); INSERT INTO codes VALUES('k',0);
        INSERT INTO codes VALUES('k',9) ON CONFLICT(k) DO UPDATE SET n=(SELECT excluded.rowid)")
    assert db.query_i64("SELECT n FROM codes") == 2
}
