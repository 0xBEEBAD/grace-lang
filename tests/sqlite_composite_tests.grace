use std.sqlite.{Sqlite}
use std.str

test "composite keys validate the complete tuple on inserts, updates and rollback" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, a TEXT, b NUMERIC, UNIQUE(a,b DESC));
        INSERT INTO t VALUES(1,'x',1),(2,'x',2),(3,'y',1),(4,'x',NULL),(5,'x',NULL)"), db.last_error())
    assert !db.exec("INSERT INTO t VALUES(6,'x','2.0')")
    assert !db.exec("UPDATE t SET b=1 WHERE id=2")
    assert db.exec("UPDATE t SET a='y', b=3 WHERE id=1")
    assert db.exec("UPDATE OR IGNORE t SET b=1 WHERE id=1")
    assert db.query_i64("SELECT b FROM t WHERE id=1") == 3
    assert db.exec("BEGIN; UPDATE t SET a='z',b=4 WHERE id=1; ROLLBACK")
    assert !db.exec("INSERT INTO t VALUES(6,'y',3)")
    assert db.exec("INSERT INTO t VALUES(6,'z',4)")
    assert db.exec("UPDATE OR REPLACE t SET b=1 WHERE id=1")
    assert db.query_i64("SELECT count(*) FROM t WHERE a='y'") == 1
    assert db.query_i64("SELECT count(*) FROM t WHERE a='x'") == 3
    assert db.query_str("PRAGMA integrity_check") == "ok"
}

test "composite primary keys expose declared order and distinguish NULL from rowid" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE p(a INTEGER, b TEXT, n INT, PRIMARY KEY(b DESC,a)) STRICT")
    let info = db.query("PRAGMA table_xinfo(p)")
    assert info.i64(0,5) == 2 && info.i64(1,5) == 1 && info.i64(2,5) == 0
    assert info.i64(0,3) == 1 && info.i64(1,3) == 1
    assert !db.exec("INSERT INTO p VALUES(NULL,'x',3)")
    assert db.exec("INSERT INTO p VALUES(5,'x',1),(5,'y',2),(6,'x',3)")
    assert !db.exec("INSERT INTO p VALUES(6,'x',4)")
    assert db.exec("INSERT INTO p VALUES(5,'x',30) ON CONFLICT(a,b) DO UPDATE SET n=n+excluded.n")
    assert db.query_i64("SELECT sum(n) FROM p") == 36
    assert !db.exec("INSERT INTO p VALUES(5,'x',9) ON CONFLICT(b) DO NOTHING")
    assert !db.exec("INSERT INTO p VALUES(5,'x',9) ON CONFLICT(b,a) DO UPDATE SET a=6")
    assert db.exec("INSERT INTO p VALUES(6,'x',1) ON CONFLICT DO NOTHING")
    assert db.exec("CREATE TABLE q(a INTEGER, b TEXT, PRIMARY KEY(a,b)); INSERT INTO q VALUES(NULL,'x'),(NULL,'x')")
    assert db.query_i64("SELECT count(*) FROM q WHERE a IS NULL") == 2
    assert db.exec("CREATE TABLE d(id INTEGER PRIMARY KEY DESC); INSERT INTO d VALUES(NULL),(NULL)")
    assert db.query_i64("SELECT count(*) FROM d WHERE id IS NULL") == 2
}

test "compound explicit indexes guard secondary components after page patch and reload" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY,a INT,b TEXT); INSERT INTO t VALUES(1,1,'x'),(2,1,'x')")
    assert !db.exec("CREATE UNIQUE INDEX u ON t(a,b)")
    assert db.exec("UPDATE t SET b='y' WHERE id=2; CREATE UNIQUE INDEX u ON t(a,b DESC)")
    assert !db.exec("UPDATE t SET b='y' WHERE id=1")
    assert db.exec("ALTER TABLE t RENAME COLUMN b TO label")
    var loaded = Sqlite.from_bytes(db.to_bytes())
    assert(loaded.is_valid(),loaded.last_error())
    assert !loaded.exec("INSERT INTO t VALUES(3,1,'x')")
    assert loaded.exec("DROP INDEX u; INSERT INTO t VALUES(3,1,'x')")
    assert loaded.query_i64("SELECT count(*) FROM t WHERE a=1") == 3
}

test "foreign keys cannot borrow a compound index prefix as a unique parent" {
    var db = Sqlite.open_memory()
    assert db.exec("PRAGMA foreign_keys=ON; CREATE TABLE p(a,b,PRIMARY KEY(a,b)); INSERT INTO p VALUES(1,2);
        CREATE TABLE c(v REFERENCES p(a))")
    assert !db.exec("INSERT INTO c VALUES(1)") && str.contains(db.last_error(),"mismatch")
}

test "composite equality probes preserve affinity, rebindings and rollback visibility" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE e(id INTEGER PRIMARY KEY, owner INTEGER, code TEXT, n REAL);
        CREATE INDEX lookup ON e(owner,code DESC,n);
        INSERT INTO e VALUES(1,8,'99',3),(2,8,'99',3),(3,8,'99',4),(4,8,NULL,3)")
    let detail = db.query("EXPLAIN QUERY PLAN SELECT id FROM e WHERE n=3 AND code='99' AND owner=8")
    assert str.contains(detail.str(0,1),"USING INDEX lookup")
    var q = db.prepare("SELECT sum(id) FROM e WHERE ?=code AND owner=? AND n=? AND id<>4")
    assert q.arg_i64(99).arg_str("008").arg_i64(3).query_i64() == 3
    assert q.reset().arg_str("99").arg_i64(8).arg_str("4.0").query_i64() == 3
    assert q.reset().arg_null().arg_i64(8).arg_i64(3).all().is_null(0,0)
    assert db.exec("BEGIN; UPDATE e SET code='33' WHERE id=2")
    assert q.reset().arg_str("99").arg_i64(8).arg_i64(3).query_i64() == 1
    assert q.reset().arg_str("33").arg_i64(8).arg_i64(3).query_i64() == 2
    assert db.rollback()
    assert q.reset().arg_str("99").arg_i64(8).arg_i64(3).query_i64() == 3
    assert db.exec("DROP INDEX lookup")
    assert q.reset().arg_str("99").arg_i64(8).arg_i64(3).query_i64() == 3
}

test "full tuple uniqueness is exact for blob keys and large integers" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE t(a,b,UNIQUE(a,b))")
    var put = db.prepare("INSERT INTO t VALUES(?,?)")
    var key = Bytes.zeroed(3)
    key[2] = 3
    assert put.arg_bytes(key).arg_i64(9007199254740993).exec() == 1
    assert put.reset().arg_bytes(key).arg_f64(9007199254740992.0).exec() == 1
    assert put.reset().arg_bytes(key).arg_i64(9007199254740992).exec() == -1
    key[2] = 4
    assert put.reset().arg_bytes(key).arg_i64(9007199254740992).exec() == 1
    var probe = db.prepare("SELECT count(*) FROM t WHERE a=? AND b=?")
    assert probe.arg_bytes(key).arg_i64(9007199254740992).query_i64() == 1
    assert probe.reset().arg_bytes(key).arg_i64(9007199254740993).query_i64() == 0
}

test "prepared composite probes keep independent scratch space and recheck extra conditions" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE t(a INTEGER,b TEXT,n INT,PRIMARY KEY(b,a)); INSERT INTO t VALUES(1,'x',11),(2,'x',22),(2,'3',33)")
    let sql = "SELECT n FROM t WHERE a=? AND b=?"
    var first = db.prepare(sql)
    var second = db.prepare(sql)
    assert first.arg_str("01").arg_str("x").step()
    assert second.arg_i64(2).arg_str("x").query_i64() == 22
    assert first.col_i64(0) == 11 && !first.step()
    assert first.reset().arg_i64(2).arg_i64(3).query_i64() == 33
    assert first.reset().arg_null().arg_str("x").all().len() == 0
    assert db.query_i64("SELECT n FROM t WHERE b='x' AND a='002'") == 22
    assert db.query("SELECT n FROM t WHERE b='x' AND a=2 AND n=21").len() == 0
    assert db.query("SELECT n FROM t WHERE b='x' AND a=2 AND a=1").len() == 0
    assert db.query("SELECT n FROM t WHERE b='x' AND a=2 LIMIT 0").len() == 0
    assert db.query_i64("SELECT n FROM t WHERE b='x' AND a=2 ORDER BY n") == 22
    assert db.exec("DROP TABLE t; CREATE TABLE t(a,b,n); INSERT INTO t VALUES(1,'x',1),(1,'x',2)")
    assert first.reset().arg_i64(1).arg_str("x").all().len() == 2
}
