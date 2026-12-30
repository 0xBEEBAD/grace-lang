use std.fs
use std.sqlite
use std.sqlite.{Sqlite}
use std.str
use std.sys

fn run_sqlite_cli(path: str, sql: str) -> str {
    var args = StrVec.new()
    args.push(sys.find_in_path("sqlite3"))
    args.push(path)
    args.push(sql)
    let status = sys.exec_capture(args)
    assert(status == 0, sys.last_stderr())
    str.trim(sys.last_stdout())
}

test "SQLite row triggers support UPDATE OF, WHEN, CASE and multi-statement bodies" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE Items(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, qty INT);
        CREATE TABLE log(event TEXT, n INT);
        CREATE TRIGGER IF NOT EXISTS add_item AFTER INSERT ON items FOR EACH ROW BEGIN
            INSERT INTO log VALUES(CASE WHEN NEW.qty IS NULL THEN 'unknown;END' ELSE 'new:' || NEW.name END, NEW.rowid);
            /* ; END; */ UPDATE Items SET qty=0 WHERE id=NEW.id AND qty IS NULL;
        END;
        CREATE TRIGGER renamed AFTER UPDATE OF name ON Items WHEN OLD.name IS NOT NEW.name BEGIN
            INSERT INTO log VALUES(OLD.name || '->' || NEW.name, OLD.id);
        END;
        CREATE TRIGGER remove_item AFTER DELETE ON Items BEGIN INSERT INTO log VALUES('del:' || OLD.name, OLD.id); END;
        INSERT INTO items(name,qty) VALUES('a',4),('b',NULL)"), db.last_error())
    assert(db.changes() == 2 && db.last_insert_rowid() == 2 && db.total_changes() == 5, "nested changes and rowids")
    assert(db.query_i64("SELECT qty FROM items WHERE id=2") == 0, "trigger update")
    assert(db.exec("UPDATE items SET qty=7; UPDATE items SET name=name; UPDATE items SET name='aa' WHERE id=1; DELETE FROM items WHERE id=2"), db.last_error())
    let log = db.query("SELECT event,n FROM log ORDER BY rowid")
    assert(log.len() == 4 && log.str(0,0) == "new:a" && log.str(1,0) == "unknown;END", "one firing per insert")
    assert(log.str(2,0) == "a->aa" && log.i64(2,1) == 1 && log.str(3,0) == "del:b", "old and new images")
    assert(db.exec("BEGIN; DROP TRIGGER renamed; UPDATE Items SET name='tmp'; ROLLBACK; UPDATE Items SET name='final'"), db.last_error())
    assert(db.row_count("log") == 5 && db.query_str("SELECT event FROM log ORDER BY rowid DESC LIMIT 1") == "aa->final", "rollback restores trigger")
}

test "SQLite BEFORE trigger RAISE distinguishes IGNORE, ABORT, FAIL and ROLLBACK" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY AUTOINCREMENT,x INT); CREATE TABLE audit(x INT);
        CREATE TRIGGER validate BEFORE INSERT ON t BEGIN
            SELECT CASE WHEN new.x=0 THEN RAISE(IGNORE) WHEN new.x=-1 THEN RAISE(ABORT,'aborted') WHEN new.x=-2 THEN RAISE(ROLLBACK,'rolled back') WHEN new.x=-3 THEN RAISE(FAIL,'failed') END;
            INSERT INTO audit VALUES(new.x);
        END"), db.last_error())
    assert(db.exec("INSERT INTO t(x) VALUES(0),(3),(0)") && db.changes() == 1 && db.last_insert_rowid() == 1, "skip only ignored rows")
    assert(db.exec("BEGIN; INSERT INTO t(x) VALUES(4)"), db.last_error())
    assert(!db.exec("INSERT INTO t(x) VALUES(5),(-1)") && db.last_code() == sqlite.SQLITE_CONSTRAINT && db.last_error() == "aborted", "abort reason")
    assert(db.in_transaction() && db.row_count("t") == 2 && db.row_count("audit") == 2, "statement effects rolled back together")
    assert(!db.exec("INSERT INTO t(x) VALUES(-2)") && !db.in_transaction() && db.row_count("t") == 1, "rollback entire transaction")
    assert(!db.exec("INSERT INTO t(x) VALUES(6),(-3),(8)") && db.last_error() == "failed", "explicit FAIL")
    assert(db.row_count("t") == 2 && db.query_i64("SELECT sum(x) FROM audit") == 9, "FAIL preserves prior rows")
    assert(db.query_i64("SELECT seq FROM sqlite_sequence") == 2, "allocation and rollback")
}

test "SQLite trigger side effects are atomic under prepared inserts, savepoints and nested failures" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY,x INT); CREATE TABLE a(x INT UNIQUE); CREATE TABLE b(x INT CHECK(x<5));
        CREATE TRIGGER ta AFTER INSERT ON t BEGIN INSERT INTO a VALUES(NEW.x); END;
        CREATE TRIGGER ab AFTER INSERT ON a BEGIN INSERT INTO b VALUES(NEW.x); END"), db.last_error())
    var ins = db.prepare("INSERT INTO t(x) VALUES(?)")
    assert(ins.arg_i64(2).exec() == 1 && db.row_count("b") == 1, "prepared trigger chain")
    assert(ins.reset().arg_i64(7).exec() == -1 && db.row_count("t") == 1 && db.row_count("a") == 1, "nested constraint undoes source row")
    assert(db.exec("BEGIN; SAVEPOINT s; INSERT INTO t(x) VALUES(3); ROLLBACK TO s; RELEASE s; COMMIT"), db.last_error())
    assert(db.row_count("t") == 1 && db.row_count("a") == 1 && db.row_count("b") == 1, "savepoint restores complete chain")
    assert(db.exec("DROP TRIGGER ta; DROP TRIGGER IF EXISTS ta"), db.last_error())
    assert(ins.reset().arg_i64(8).exec() == 1 && db.row_count("a") == 1, "prepared statement observes trigger drop")
    assert(db.exec("CREATE TRIGGER ta AFTER INSERT ON t BEGIN INSERT INTO a VALUES(new.x); END"), db.last_error())
    assert(ins.reset().arg_i64(4).exec() == 1 && db.row_count("b") == 2, "prepared statement observes recreation")
}

test "SQLite INSTEAD OF view triggers use old and proposed rows with RETURNING" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE base(id INTEGER PRIMARY KEY,n TEXT); CREATE VIEW names(k,label) AS SELECT id,n FROM base;
        CREATE TRIGGER vi INSTEAD OF INSERT ON names BEGIN INSERT INTO base VALUES(NEW.k,NEW.label); END;
        CREATE TRIGGER vu INSTEAD OF UPDATE OF label ON names WHEN OLD.label <> NEW.label BEGIN UPDATE base SET n=NEW.label WHERE id=OLD.k; END;
        CREATE TRIGGER vd INSTEAD OF DELETE ON names BEGIN DELETE FROM base WHERE id=OLD.k; END"), db.last_error())
    let added = db.query("INSERT INTO names(label) VALUES('a'),('b') RETURNING *")
    assert(added.len() == 2 && added.is_null(0,0) && added.str(1,1) == "b" && db.changes() == 0, "view inserts return proposed values")
    assert(db.exec("INSERT INTO names SELECT 3, 'c'") && db.row_count("base") == 3, "view INSERT SELECT")
    let updated = db.query("UPDATE names SET label=upper(label) WHERE k>=2 RETURNING k,label")
    assert(updated.len() == 2 && updated.str(0,1) == "B" && db.query_str("SELECT n FROM base WHERE id=3") == "C", "view updates")
    let deleted = db.query("DELETE FROM names WHERE k=1 RETURNING *")
    assert(deleted.len() == 1 && deleted.str(0,1) == "a" && db.row_count("base") == 2 && db.changes() == 0, "view deletes")
    assert(db.exec("DROP VIEW names") && db.query_i64("SELECT count(*) FROM sqlite_schema WHERE type='trigger'") == 0, "drop view removes triggers")
}

test "SQLite recursive triggers, row snapshots and guarded recursion" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(n INT); CREATE TRIGGER repeat_insert AFTER INSERT ON t WHEN NEW.n<4 BEGIN INSERT INTO t VALUES(NEW.n+1); END;
        INSERT INTO t VALUES(1)"), db.last_error())
    assert(db.row_count("t") == 2 && db.query_i64("PRAGMA recursive_triggers") == 0, "non-recursive default")
    assert(db.exec("DELETE FROM t; PRAGMA recursive_triggers=ON; INSERT INTO t VALUES(1)"), db.last_error())
    assert(db.row_count("t") == 4 && db.query_i64("SELECT sum(n) FROM t") == 10, "nested OLD and NEW scopes")
    assert(db.exec("DROP TRIGGER repeat_insert; CREATE TRIGGER forever AFTER INSERT ON t BEGIN INSERT INTO t VALUES(NEW.n); END"), db.last_error())
    assert(!db.exec("INSERT INTO t VALUES(1)") && str.contains(db.last_error(), "recursion") && db.row_count("t") == 4, "recursion bound rolls back")
    assert(db.exec("DROP TRIGGER forever; CREATE TRIGGER immutable AFTER UPDATE OF n ON t BEGIN UPDATE t SET n=99 WHERE rowid=NEW.rowid AND n<>99; END"), db.last_error())
    let result = db.query("UPDATE t SET n=12 WHERE n=1 RETURNING n")
    assert(result.len() == 1 && result.i64(0,0) == 12 && db.query_i64("SELECT n FROM t WHERE n=99") == 99, "RETURNING precedes AFTER effects")
}

test "SQLite trigger grammar and row scope reject invalid or unsupported operations" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(n INT); CREATE VIEW v AS SELECT n FROM t"), db.last_error())
    assert(!db.exec("CREATE TRIGGER bad AFTER INSERT ON v BEGIN SELECT 1; END"), "table trigger on view")
    assert(!db.exec("CREATE TRIGGER bad INSTEAD OF DELETE ON t BEGIN SELECT 1; END"), "view trigger on table")
    assert(!db.exec("CREATE TRIGGER bad AFTER INSERT ON missing BEGIN SELECT 1; END"), "missing target")
    assert(!db.exec("CREATE TRIGGER bad AFTER INSERT ON t BEGIN DROP TABLE t; END") && db.has_table("t"), "no DDL in body")
    assert(!db.exec("CREATE TRIGGER bad AFTER INSERT ON t BEGIN SELECT ?; END"), "parameters forbidden")
    assert(!db.exec("CREATE TRIGGER bad AFTER INSERT ON t BEGIN INSERT INTO t VALUES(1) RETURNING *; END"), "nested returning")
    assert(!db.exec("CREATE TRIGGER bad AFTER INSERT ON t BEGIN SELECT 1 END"), "missing body terminator")
    assert(db.exec("CREATE TRIGGER bad AFTER INSERT ON t BEGIN SELECT OLD.n; END"), db.last_error())
    assert(!db.exec("INSERT INTO t VALUES(1)") && db.row_count("t") == 0, "OLD unavailable during insert")
    assert(!db.exec("CREATE TRIGGER bad AFTER INSERT ON t BEGIN SELECT 1; END"), "duplicate name")
}

test "SQLite trigger bodies use fresh subqueries, stable UPDATE targets and foreign key validation" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON;
        CREATE TABLE p(id INTEGER PRIMARY KEY); CREATE TABLE c(id INTEGER PRIMARY KEY REFERENCES p ON DELETE CASCADE);
        CREATE TABLE seen(id INT, n INT);
        CREATE TRIGGER fill_child AFTER INSERT ON p WHEN NOT EXISTS(SELECT 1 FROM c WHERE id=NEW.id) BEGIN
            INSERT INTO c VALUES(NEW.id);
            INSERT INTO seen VALUES(NEW.id,(SELECT count(*) FROM c));
        END;
        CREATE TRIGGER gone AFTER DELETE ON c BEGIN INSERT INTO seen VALUES(OLD.id,-1); END;
        INSERT INTO p VALUES(1),(2),(3)"), db.last_error())
    assert(db.query_i64("SELECT sum(n) FROM seen") == 6, "fresh nested result per firing")
    assert(db.exec("DELETE FROM p WHERE id=2") && db.query_i64("SELECT sum(n) FROM seen") == 5, "cascade fires child trigger")
    assert(db.exec("CREATE TRIGGER broken AFTER INSERT ON p BEGIN INSERT INTO c VALUES(999); END"), db.last_error())
    assert(!db.exec("INSERT INTO p VALUES(4)") && db.row_count("p") == 2 && db.row_count("c") == 2, "validate full trigger chain")
    assert(db.exec("DROP TRIGGER broken; CREATE TABLE changed(id INTEGER PRIMARY KEY, n INT);
        INSERT INTO changed VALUES(1,0),(2,1);
        CREATE TRIGGER touches AFTER UPDATE ON changed WHEN NEW.id=1 BEGIN
            UPDATE changed SET n=0 WHERE id=2;
            INSERT INTO changed VALUES(3,0);
        END;
        UPDATE changed SET n=5 WHERE n=0"), db.last_error())
    assert(db.changes() == 1 && db.query_i64("SELECT sum(n) FROM changed") == 5, "later matching and appended rows are not new UPDATE targets")
}

test "SQLite CLI and Grace agree on trigger effects across schema rewrites" {
    if sys.find_in_path("sqlite3") == "" { return }
    let dir = fs.make_temp_dir("grace-trigger-runtime-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir, "test.db")
    let oracle = fs.path_join(dir, "oracle.db")
    let schema = "CREATE TABLE inventory(id INTEGER PRIMARY KEY, qty INT);
        CREATE TABLE audit(kind TEXT, item INT, delta INT);
        CREATE TRIGGER guard BEFORE INSERT ON inventory WHEN NEW.qty < 0 BEGIN SELECT RAISE(IGNORE); END;
        CREATE TRIGGER added AFTER INSERT ON inventory BEGIN INSERT INTO audit VALUES('add',NEW.id,NEW.qty); END;
        CREATE TRIGGER changed AFTER UPDATE OF qty ON inventory WHEN NEW.qty IS NOT OLD.qty BEGIN
            INSERT INTO audit VALUES('delta',OLD.id,NEW.qty-OLD.qty);
        END;
        CREATE VIEW stock AS SELECT * FROM inventory;
        CREATE TRIGGER dispose INSTEAD OF DELETE ON stock BEGIN
            DELETE FROM inventory WHERE id=OLD.id;
            INSERT INTO audit VALUES('delete',OLD.id,-OLD.qty);
        END"
    let writes = "INSERT INTO inventory VALUES(1,7),(2,3),(3,-1);
        UPDATE inventory SET qty=qty+2;
        DELETE FROM stock WHERE id=2;
        INSERT INTO inventory VALUES(1,18) ON CONFLICT(id) DO UPDATE SET qty=excluded.qty"
    let report = "PRAGMA integrity_check; SELECT id,qty FROM inventory ORDER BY id; SELECT kind,item,delta FROM audit ORDER BY rowid"
    let expected = run_sqlite_cli(oracle, schema + "; " + writes + "; " + report)
    let _ = run_sqlite_cli(path, schema)
    var db = Sqlite.open(path)
    assert(db.is_valid() && db.exec(writes), db.last_error())
    assert(db.exec("CREATE TRIGGER zero BEFORE UPDATE ON inventory WHEN NEW.qty=0 BEGIN SELECT RAISE(IGNORE); END"), db.last_error())
    db.close()
    let actual = run_sqlite_cli(path, "UPDATE inventory SET qty=0; " + report)
    assert(actual == expected, "SQLite checks Grace writer and trigger behavior: " + actual)
    var again = Sqlite.open(path)
    assert(again.is_valid() && again.exec("UPDATE inventory SET qty=0") && again.query_i64("SELECT qty FROM inventory") == 18, "reload preserved BEFORE trigger")
    again.close()
}
