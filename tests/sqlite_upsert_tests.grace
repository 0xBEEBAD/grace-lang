use std.sqlite.{Sqlite, SQLITE_CONSTRAINT, SQLITE_ERROR}

test "targeted SQLite UPSERT cannot suppress a different unique conflict" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, k TEXT UNIQUE, v INTEGER NOT NULL); INSERT INTO t VALUES(1,'a',10),(2,'b',20)")
    assert !db.exec("INSERT INTO t VALUES(3,'a',1) ON CONFLICT(id) DO NOTHING")
    assert db.last_code() == SQLITE_CONSTRAINT
    assert !db.exec("INSERT INTO t VALUES(3,'a',1) ON CONFLICT(id) DO UPDATE SET v=0")
    assert db.query_i64("SELECT v FROM t WHERE id=1") == 10
    assert !db.exec("INSERT INTO t VALUES(1,'a',NULL) ON CONFLICT(k) DO NOTHING")
    assert !db.exec("INSERT INTO t VALUES(5,'c',30) ON CONFLICT(v) DO NOTHING")
    assert db.last_code() == SQLITE_ERROR
    assert !db.exec("INSERT INTO t VALUES(5,'c',30) ON CONFLICT(id) DO UPDATE SET missing=1")
    assert db.row_count("t") == 2
}

test "SQLite UPSERT clauses run in order with predicates, RETURNING and excluded keys" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, k TEXT UNIQUE, n INT); INSERT INTO t VALUES(1,'a',10),(2,'b',20)")
    var q = db.prepare("INSERT INTO t VALUES(?,?,?) ON CONFLICT(k) DO UPDATE SET n=excluded.n WHERE excluded.n > t.n ON CONFLICT(id) DO NOTHING RETURNING *")
    assert(q.is_valid(), q.last_error())
    assert q.arg_i64(1).arg_str("b").arg_i64(30).all().i64(0,0) == 2
    assert q.reset().arg_i64(8).arg_str("a").arg_i64(9).all().len() == 0 && db.changes() == 0
    assert q.reset().arg_i64(2).arg_str("c").arg_i64(1).all().len() == 0
    assert q.reset().arg_i64(4).arg_str("d").arg_i64(5).all().len() == 1
    assert db.query_i64("SELECT sum(n) FROM t") == 45
    assert db.exec("INSERT INTO t(k,n) VALUES('b',1) ON CONFLICT(k) DO UPDATE SET id=excluded.id")
    assert db.query_i64("SELECT n FROM t WHERE id=5") == 30
    assert !db.exec("INSERT INTO t VALUES(6,'e',44),(1,'a',70) ON CONFLICT(k) DO UPDATE SET id=5")
    assert db.row_count("t") == 3
}

test "SQLite UPSERT revalidates targets after index DDL and preserves sequence on no-op" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE m(id INTEGER PRIMARY KEY AUTOINCREMENT,k TEXT); CREATE UNIQUE INDEX m_key ON m(k)")
    var q = db.prepare("INSERT INTO m(k) VALUES(?) ON CONFLICT(k) DO UPDATE SET k=excluded.k WHERE 0")
    assert q.arg_str("one").exec() == 1
    assert q.reset().arg_str("one").exec() == 0
    assert db.query_i64("SELECT seq FROM sqlite_sequence WHERE name='m'") == 2
    assert db.exec("DROP INDEX m_key")
    assert q.reset().arg_str("two").exec() == -1
    assert db.row_count("m") == 1
}
