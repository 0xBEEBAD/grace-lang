use std.fs
use std.sqlite
use std.sqlite.{Sqlite}
use std.str
use std.sys

fn actions_cli(path: str, sql: str) -> str {
    var argv = StrVec.new()
    argv.push(sys.find_in_path("sqlite3"))
    argv.push(path)
    argv.push(sql)
    let status = sys.exec_capture(argv)
    assert(status == 0, sys.last_stderr())
    str.trim(sys.last_stdout())
}

test "SQLite cascades match the entire permuted parent key and skip partial NULL references" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON;
        CREATE TABLE parent(tenant INT, code TEXT, PRIMARY KEY(tenant,code));
        CREATE TABLE child(id INTEGER PRIMARY KEY, ref TEXT, tenant INT,
            FOREIGN KEY(ref,tenant) REFERENCES parent(code,tenant) ON UPDATE CASCADE ON DELETE CASCADE);
        CREATE INDEX by_ref ON child(tenant DESC,ref);
        INSERT INTO parent VALUES(1,'A'),(1,'B'),(2,'A');
        INSERT INTO child VALUES(10,'A',1),(11,'A',2),(12,'B',1),(13,NULL,1),(14,'A',NULL),(15,'A',1);
        BEGIN; SAVEPOINT s; UPDATE parent SET tenant=7 WHERE tenant=1 AND code='A'"), db.last_error())
    assert(db.changes() == 1 && db.query_i64("SELECT count(*) FROM child WHERE tenant=7") == 2, "only the matching tuple changes")
    assert(db.query_i64("SELECT tenant FROM child WHERE id=13") == 1 && db.query_str("SELECT ref FROM child WHERE id=14") == "A", "partial NULL key untouched")
    assert(db.exec("ROLLBACK TO s; RELEASE s; COMMIT; UPDATE parent SET code='Z',tenant=8 WHERE tenant=1 AND code='A'"), db.last_error())
    assert(db.query_i64("SELECT count(*) FROM child WHERE ref='Z' AND tenant=8") == 2, "stale hash links ignored after rollback")
    assert(db.exec("DELETE FROM parent WHERE tenant=8 AND code='Z'"), db.last_error())
    assert(db.row_count("child") == 4 && db.query_i64("SELECT sum(id) FROM child") == 50, "delete requires every component")
    assert(db.query("PRAGMA foreign_key_check").is_empty() && db.query_str("PRAGMA integrity_check") == "ok", "indexes restored")
}

test "SQLite applies a composite SET once to checks, row triggers and downstream cascades" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON;
        CREATE TABLE root(a INT,b INT,PRIMARY KEY(a,b));
        CREATE TABLE mid(x INT,y INT,CHECK(x*10=y),UNIQUE(x,y),
            FOREIGN KEY(x,y) REFERENCES root ON UPDATE CASCADE ON DELETE CASCADE);
        CREATE TABLE leaf(u INT,v INT,CHECK(u=v*10),
            FOREIGN KEY(u,v) REFERENCES mid(y,x) ON UPDATE CASCADE ON DELETE SET NULL);
        CREATE TABLE events(phase TEXT, a INT,b INT,c INT,d INT);
        CREATE TRIGGER b BEFORE UPDATE OF y ON mid BEGIN INSERT INTO events VALUES('before',OLD.x,OLD.y,NEW.x,NEW.y); END;
        CREATE TRIGGER a AFTER UPDATE OF x ON mid BEGIN INSERT INTO events VALUES('after',OLD.x,OLD.y,NEW.x,NEW.y); END;
        INSERT INTO root VALUES(1,10); INSERT INTO mid VALUES(1,10); INSERT INTO leaf VALUES(10,1);
        UPDATE root SET a=3,b=30"), db.last_error())
    let events = db.query("SELECT * FROM events ORDER BY rowid")
    assert(events.len() == 2 && events.str(0,0) == "before" && events.str(1,0) == "after", "one trigger firing per timing")
    for i in 0..2 {
        assert(events.i64(i,1) == 1 && events.i64(i,2) == 10 && events.i64(i,3) == 3 && events.i64(i,4) == 30, "complete OLD and NEW images")
    }
    assert(db.query_i64("SELECT u+v FROM leaf") == 33 && db.changes() == 1, "downstream sees the complete intermediate row")
    assert(!db.exec("UPDATE root SET b=31") && db.last_code() == sqlite.SQLITE_CONSTRAINT, "invalid child CHECK")
    assert(db.row_count("events") == 2 && db.query_i64("SELECT b FROM root") == 30 && db.query_i64("SELECT y FROM mid") == 30, "nested trigger and parent change undone")
    assert(db.exec("BEGIN; DELETE FROM root"), db.last_error())
    assert(db.row_count("mid") == 0 && db.query_i64("SELECT count(*) FROM leaf WHERE u IS NULL AND v IS NULL") == 1, "delete then downstream SET NULL")
    assert(db.rollback() && db.query_i64("SELECT u+v FROM leaf") == 33 && db.row_count("mid") == 1, "restore full cascade")
}

test "SQLite composite SET DEFAULT and SET NULL must produce a legal child row" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON; CREATE TABLE p(a INT,b TEXT, UNIQUE(b,a));
        CREATE TABLE d(x INT DEFAULT 0,y TEXT DEFAULT 'fallback',UNIQUE(x,y),
            FOREIGN KEY(x,y) REFERENCES p(a,b) ON DELETE SET DEFAULT ON UPDATE SET DEFAULT);
        CREATE TABLE n(x INT,y TEXT,CHECK((x IS NULL)=(y IS NULL)),
            FOREIGN KEY(x,y) REFERENCES p(a,b) ON DELETE SET NULL ON UPDATE SET NULL);
        INSERT INTO p VALUES(1,'a'),(2,'b'),(0,'other'); INSERT INTO d VALUES(1,'a'),(2,'b');
        INSERT INTO n VALUES(1,'a'),(2,'b')"), db.last_error())
    assert(!db.exec("DELETE FROM p WHERE a=1") && db.last_code() == sqlite.SQLITE_CONSTRAINT, "default has no matching complete key")
    assert(db.query_i64("SELECT sum(x) FROM n") == 3 && db.row_count("p") == 3, "prior actions rolled back")
    assert(db.exec("INSERT INTO p VALUES(0,'fallback'); UPDATE p SET a=5 WHERE a=1"), db.last_error())
    assert(db.query_str("SELECT y FROM d WHERE x=0") == "fallback" && db.query_i64("SELECT count(*) FROM n WHERE x IS NULL AND y IS NULL") == 1, "all fields replaced")
    assert(!db.exec("DELETE FROM p WHERE a=2"), "second SET DEFAULT would violate composite uniqueness")
    assert(db.query_i64("SELECT x FROM n WHERE y='b'") == 2, "all effects atomic")
    assert(db.exec("DELETE FROM d WHERE x=0; DELETE FROM p WHERE a=2") && db.query_str("SELECT y FROM d") == "fallback", "retry after resolving collision")
    assert(db.query("PRAGMA foreign_key_check").is_empty(), db.last_error())
}

test "SQLite composite RESTRICT is immediate and full-key matching uses parent affinity" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON; CREATE TABLE p(id INT,k TEXT,PRIMARY KEY(id,k));
        CREATE TABLE c(s TEXT,n INT, FOREIGN KEY(s,n) REFERENCES p(id,k) ON UPDATE RESTRICT ON DELETE RESTRICT DEFERRABLE INITIALLY DEFERRED);
        CREATE INDEX mixed ON c(s,n);
        INSERT INTO p VALUES(1,'11'),(1,'12'),(2,'11');
        INSERT INTO c VALUES('001',11),(NULL,11),('001',NULL); BEGIN"), db.last_error())
    assert(db.exec("DELETE FROM p WHERE k='12'; UPDATE p SET k='22' WHERE id=2"), "shared components do not restrict")
    assert(!db.exec("UPDATE p SET k='13' WHERE id=1") && db.in_transaction(), "RESTRICT despite deferred declaration")
    assert(!db.exec("DELETE FROM p WHERE id=1"), "equivalent values under parent affinity")
    assert(db.exec("PRAGMA defer_foreign_keys=ON; DELETE FROM p WHERE id=1"), db.last_error())
    assert(!db.commit() && db.exec("INSERT INTO p VALUES(1,'11'); COMMIT"), "repair complete tuple before commit")
    assert(db.query_str("PRAGMA integrity_check") == "ok", "valid state")
}

test "SQLite self-referencing composite actions terminate and handle cycles under rollback" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON;
        CREATE TABLE tree(tenant INT,id INT,pt INT,pi INT,PRIMARY KEY(tenant,id),
            FOREIGN KEY(pt,pi) REFERENCES tree ON UPDATE CASCADE ON DELETE CASCADE);
        CREATE INDEX by_parent ON tree(pi,pt);
        INSERT INTO tree VALUES(1,1,1,2),(1,2,1,1),(2,1,2,1),(3,1,1,NULL);
        BEGIN; UPDATE tree SET tenant=7,id=8 WHERE tenant=1 AND id=1"), db.last_error())
    assert(db.query_i64("SELECT pt*10+pi FROM tree WHERE tenant=1 AND id=2") == 78, "cycle follows renamed tuple")
    assert(db.exec("DELETE FROM tree WHERE tenant=7") && db.row_count("tree") == 2, "cycle terminates after deleting both nodes")
    assert(db.rollback() && db.row_count("tree") == 4, "rollback restores both nodes")
    assert(db.exec("UPDATE tree SET tenant=5,id=6 WHERE tenant=2 AND id=1"), db.last_error())
    assert(db.query_i64("SELECT pt*10+pi FROM tree WHERE tenant=5") == 56, "self-reference updated")
    assert(db.query("PRAGMA foreign_key_check").is_empty(), db.last_error())
}

test "SQLite CLI and Grace exchange composite actions in declaration order" {
    if sys.find_in_path("sqlite3") == "" { return }
    let dir = fs.make_temp_dir("grace-composite-actions-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir,"actions.db")
    let oracle = fs.path_join(dir,"oracle.db")
    let schema = "PRAGMA foreign_keys=ON; CREATE TABLE parent(a INTEGER,b TEXT,PRIMARY KEY(b,a));
        CREATE TABLE child(id INTEGER PRIMARY KEY,x INTEGER,y TEXT,FOREIGN KEY(x,y) REFERENCES parent(a,b) ON UPDATE CASCADE ON DELETE SET NULL);
        CREATE INDEX by_child ON child(y DESC,x);
        INSERT INTO parent VALUES(1,'a'),(1,'b'),(2,'b'); INSERT INTO child VALUES(1,1,'b'),(2,2,'b'),(3,1,'a'),(4,1,NULL)"
    let changes = "PRAGMA foreign_keys=ON; UPDATE parent SET b='new',a=11 WHERE b='b' AND a=1; DELETE FROM parent WHERE b='a'"
    let report = "PRAGMA integrity_check; PRAGMA foreign_key_check; PRAGMA foreign_key_list(child); SELECT * FROM child ORDER BY id"
    let expected = actions_cli(oracle, schema + "; " + changes + "; " + report)
    let _ = actions_cli(path, schema)
    var db = Sqlite.open(path)
    assert(db.is_valid() && db.exec(changes), db.last_error())
    assert(db.exec("CREATE TABLE extra(k TEXT,i INTEGER,FOREIGN KEY(k,i) REFERENCES parent ON DELETE CASCADE ON UPDATE CASCADE); INSERT INTO extra VALUES('new',11)"), db.last_error())
    db.close()
    let actual = actions_cli(path, report)
    assert(actual == expected, "SQLite checks Grace action effects and definitions: " + actual)
    let last = actions_cli(path, "PRAGMA foreign_keys=ON; UPDATE parent SET b='again' WHERE a=11; SELECT k,i FROM extra; DELETE FROM parent WHERE a=11; SELECT count(*) FROM extra; PRAGMA integrity_check")
    assert(last == "again|11\n0\nok", "SQLite executes Grace-created implicit primary key references")
}

test "SQLite composite actions preserve integer rowid aliases and repeated child references" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON; CREATE TABLE p(a INT,b INT,PRIMARY KEY(a,b));
        CREATE TABLE c(id INTEGER PRIMARY KEY, k INT,FOREIGN KEY(id,k) REFERENCES p ON UPDATE CASCADE ON DELETE SET NULL);
        INSERT INTO p VALUES(1,1); INSERT INTO c VALUES(1,1),(2,NULL)"), db.last_error())
    assert(!db.exec("UPDATE p SET a=2,b=3"), "child rowid collision blocks composite change")
    assert(db.query_i64("SELECT k FROM c WHERE id=1") == 1, "failed update leaves original rowid lookup")
    assert(db.exec("UPDATE p SET a=3,b=4") && db.query_i64("SELECT k FROM c WHERE id=3") == 4, "rowid alias rekeyed")
    assert(!db.exec("DELETE FROM p") && db.row_count("p") == 1, "SET NULL cannot clear integer primary key")
    assert(db.exec("CREATE TABLE repeated(x INT, y INT, FOREIGN KEY(x,x) REFERENCES p ON DELETE CASCADE);
        CREATE INDEX not_a_match ON repeated(x,y); INSERT INTO p VALUES(5,5); INSERT INTO repeated VALUES(5,7);
        DELETE FROM p WHERE a=5"), db.last_error())
    assert(db.row_count("repeated") == 0 && db.query("PRAGMA foreign_key_check").is_empty(), "partial index coverage cannot hide repeated key")
}
