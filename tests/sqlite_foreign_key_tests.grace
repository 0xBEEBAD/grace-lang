use std.crypto
use std.enc
use std.fs
use std.sqlite
use std.sqlite.{Sqlite}
use std.str
use std.sys

fn fk_path() -> str {
    fs.path_join(sys.temp_dir(), "grace-sqlite-fk-" + enc.hex_encode_bytes(crypto.random_bytes(16)) + ".db")
}

fn sqlite_cli(path: str, sql: str) -> str {
    var argv = StrVec.new()
    argv.push(sys.find_in_path("sqlite3"))
    argv.push(path)
    argv.push(sql)
    let status = sys.exec_capture(argv)
    assert(status == 0, "SQLite CLI: " + sys.last_stderr())
    str.trim(sys.last_stdout())
}

test "SQLite foreign keys use parent affinity, implicit primary keys and unique indexes" {
    var db = Sqlite.open_memory()
    assert(db.query_i64("PRAGMA foreign_keys") == 0, "default off")
    db.foreign_keys(true)
    assert(db.query_i64("PRAGMA foreign_keys") == 1, "per-connection switch")
    assert(db.exec("CREATE TABLE child(id INTEGER PRIMARY KEY AUTOINCREMENT, p TEXT REFERENCES Parent, code INTEGER,
        CONSTRAINT by_code FOREIGN KEY(code) REFERENCES Parent(code) ON DELETE NO ACTION ON UPDATE NO ACTION);
        CREATE TABLE Parent(id INTEGER PRIMARY KEY, code TEXT UNIQUE);
        INSERT INTO Parent VALUES(1,'12'),(2,'15')"), db.last_error())
    let info = db.query("PRAGMA foreign_key_list(child)")
    assert(info.len() == 2 && info.col_count() == 8 && info.i64(0,0) == 0 && info.i64(1,0) == 1, "SQLite constraint ids")
    assert(info.str(0,2) == "Parent" && info.str(0,3) == "code" && info.str(0,4) == "code", "table key")
    assert(info.str(1,3) == "p" && info.is_null(1,4) && info.str(1,5) == "NO ACTION" && info.str(1,7) == "NONE", "implicit key metadata")
    var ins = db.prepare("INSERT INTO child(p,code) VALUES(?,?)")
    assert(ins.arg_str("001").arg_i64(12).exec() == 1, "parent affinities")
    assert(db.query_str("SELECT p FROM child") == "001", "stored child value unchanged")
    assert(ins.reset().arg_str("3").arg_i64(12).exec() == -1 && db.last_code() == sqlite.SQLITE_CONSTRAINT, "prepared primary-key rejection")
    assert(ins.reset().arg_str("1").arg_i64(99).exec() == -1, "prepared unique-key rejection")
    assert(ins.reset().arg_null().arg_null().exec() == 1 && db.last_insert_rowid() == 2, "NULL keys pass and failed inserts roll back sequence")
    assert(!db.exec("INSERT OR IGNORE INTO child(p) VALUES('3')"), "foreign key errors cannot be ignored")
    assert(!db.exec("UPDATE OR IGNORE child SET code=30 WHERE id=1"), "point update")
    assert(!db.exec("UPDATE Parent SET code='18' WHERE id=1"), "referenced unique value cannot change")
    assert(!db.exec("UPDATE Parent SET id=7 WHERE id=1"), "referenced rowid cannot change")
    assert(!db.exec("DELETE FROM Parent WHERE id=1") && !db.exec("DROP TABLE Parent"), "referenced parent is protected")
    assert(db.exec("DELETE FROM Parent WHERE id=2"), "unreferenced key")
    assert(db.query("PRAGMA foreign_key_check").len() == 0 && db.row_count("child") == 2, "valid references")
}

test "SQLite foreign keys check the statement result and roll back failed batches" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON; CREATE TABLE tree(id INTEGER PRIMARY KEY, link INT REFERENCES tree);
        INSERT INTO tree VALUES(1,2),(2,2),(3,NULL)"), db.last_error())
    assert(!db.exec("INSERT INTO tree VALUES(5,2),(6,7)") && db.row_count("tree") == 3, "statement rollback")
    assert(db.exec("BEGIN; PRAGMA foreign_keys=OFF") && db.query_i64("PRAGMA foreign_keys") == 1, "toggle is ignored inside transaction")
    assert(db.exec("INSERT INTO tree VALUES(4,3)"), "prior transaction work")
    assert(!db.exec("DELETE FROM tree WHERE id>=2") && db.row_count("tree") == 4, "multiple removed keys")
    assert(db.exec("DELETE FROM tree WHERE id<=2; COMMIT") && db.row_count("tree") == 2, "self references deleted together")
    assert(db.exec("CREATE TABLE p(id INTEGER PRIMARY KEY, k TEXT UNIQUE); CREATE TABLE c(v TEXT REFERENCES p(k));
        INSERT INTO p VALUES(1,'a'),(2,'b'); INSERT INTO c VALUES('a')"), db.last_error())
    assert(db.exec("INSERT OR REPLACE INTO p VALUES(3,'a')"), "replacement preserves referenced unique key")
    assert(!db.exec("INSERT OR REPLACE INTO p VALUES(3,'lost')"), "replacement cannot abandon key")
    assert(!db.exec("INSERT INTO p VALUES(3,'c') ON CONFLICT(id) DO UPDATE SET k=excluded.k"), "UPSERT cannot abandon key")
    assert(db.query_str("SELECT k FROM p WHERE id=3") == "a" && db.query_str("PRAGMA integrity_check") == "ok", "indexes restored")
}

test "SQLite deferred foreign keys allow repair after a failed commit and respect savepoints" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON; CREATE TABLE p(k TEXT PRIMARY KEY);
        CREATE TABLE d(id INTEGER PRIMARY KEY, k TEXT REFERENCES p DEFERRABLE INITIALLY DEFERRED);
        CREATE TABLE i(k TEXT REFERENCES p(k) NOT DEFERRABLE INITIALLY IMMEDIATE)"), db.last_error())
    assert(!db.exec("INSERT INTO d VALUES(1,'missing')") && !db.in_transaction() && db.row_count("d") == 0, "autocommit failure")
    assert(db.exec("BEGIN; INSERT INTO d VALUES(1,'a'); SAVEPOINT inner1; INSERT INTO d VALUES(2,'b'); RELEASE inner1"), db.last_error())
    assert(!db.exec("INSERT INTO i VALUES('a')"), "immediate key remains immediate")
    assert(!db.commit() && db.in_transaction() && db.last_code() == sqlite.SQLITE_CONSTRAINT, "failed commit retains transaction")
    assert(db.query("PRAGMA foreign_key_check(d)").len() == 2, "pending violations visible")
    assert(db.exec("INSERT INTO p VALUES('a'); UPDATE d SET k=NULL WHERE id=2; COMMIT"), db.last_error())
    assert(db.exec("BEGIN; SAVEPOINT inner2; DELETE FROM p; ROLLBACK TO inner2; RELEASE inner2; COMMIT"), "rollback drops pending violations")
    assert(db.exec("SAVEPOINT outer1; DELETE FROM p"), db.last_error())
    assert(!db.release("outer1") && db.in_transaction(), "outer release enforces deferred keys")
    assert(db.exec("DELETE FROM d; RELEASE outer1"), "repair by removing child")
    assert(db.exec("BEGIN; PRAGMA defer_foreign_keys=ON; INSERT INTO i VALUES('late')"), db.last_error())
    assert(!db.commit() && db.exec("INSERT INTO p VALUES('late'); COMMIT"), db.last_error())
    assert(db.query_i64("PRAGMA defer_foreign_keys") == 0, "reset after commit")
    assert(db.exec("BEGIN; PRAGMA defer_foreign_keys=ON; DELETE FROM p; ROLLBACK"), db.last_error())
    assert(db.query_i64("PRAGMA defer_foreign_keys") == 0 && db.row_count("p") == 1, "reset after rollback")
}

test "SQLite foreign_key_check reports existing orphans without rejecting unrelated writes" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE p(id INTEGER PRIMARY KEY); CREATE TABLE c(id INTEGER PRIMARY KEY, p REFERENCES p, note TEXT);
        INSERT INTO c VALUES(9,5,'orphan'); INSERT INTO p VALUES(7); PRAGMA foreign_keys=ON"), db.last_error())
    let broken = db.query("PRAGMA foreign_key_check(c)")
    assert(broken.len() == 1 && broken.str(0,0) == "c" && broken.i64(0,1) == 9 && broken.str(0,2) == "p" && broken.i64(0,3) == 0, "orphan metadata")
    assert(db.exec("UPDATE c SET note='unrelated'; DELETE FROM p; INSERT INTO p VALUES(5)"), db.last_error())
    assert(db.query("PRAGMA foreign_key_check").len() == 0, "repair existing orphan")
    assert(db.exec("CREATE TABLE more(k TEXT REFERENCES later(k)); CREATE TABLE later(k TEXT)"), db.last_error())
    assert(!db.exec("INSERT INTO more VALUES('abc')") && str.contains(db.last_error(), "mismatch"), "non-unique parent rejected")
    assert(db.exec("CREATE UNIQUE INDEX unique_k ON later(k); INSERT INTO later VALUES('abc'); INSERT INTO more VALUES('abc')"), db.last_error())
    assert(db.exec("DROP INDEX unique_k") && !db.exec("INSERT INTO more VALUES('abc')"), "missing unique index rechecked")
}

test "SQLite ALTER REFERENCES and malformed foreign key actions preserve schema" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON; CREATE TABLE p(id INTEGER PRIMARY KEY); CREATE TABLE records(id INTEGER PRIMARY KEY, CHECK(id>0)); INSERT INTO records VALUES(1)"), db.last_error())
    assert(!db.exec("ALTER TABLE records ADD COLUMN bad INT DEFAULT 2 REFERENCES p"), "non-null default on existing records")
    assert(db.exec("BEGIN; ALTER TABLE records ADD COLUMN temp INT REFERENCES p"), db.last_error())
    assert(!db.exec("UPDATE records SET temp=5") && db.rollback(), "new reference checked and rolled back")
    assert(db.query("PRAGMA foreign_key_list(records)").len() == 0, "old schema restored")
    assert(db.exec("ALTER TABLE records ADD COLUMN owner INT REFERENCES p"), db.last_error())
    assert(!db.exec("UPDATE records SET owner=4 WHERE id=1"), "persisted reference")
    assert(!db.exec("CREATE TABLE bad(x REFERENCES p ON DELETE UNKNOWN)") && str.contains(db.last_error(), "invalid foreign key action"), "unknown action")
    assert(!db.exec("CREATE TABLE bad(x REFERENCES p ON INSERT RESTRICT)"), "invalid action event")
    assert(!db.exec("CREATE TABLE bad(x REFERENCES p ON DELETE SET)"), "missing SET argument")
    assert(!db.exec("CREATE TABLE bad(x REFERENCES p MATCH)"), "missing MATCH name")
    assert(!db.exec("CREATE TABLE bad(x,y,FOREIGN KEY(x,y) REFERENCES p(id))"), "different column counts")
    assert(!db.exec("CREATE TABLE bad(x REFERENCES p(id,id))") && !db.has_table("bad"), "unsupported DDL leaves no effect")
    var again = Sqlite.from_bytes(db.to_bytes())
    again.foreign_keys(true)
    assert(again.is_valid() && !again.exec("UPDATE records SET owner=7") && !again.exec("INSERT INTO records VALUES(-1,NULL)"), "both checks restored")
}

test "SQLite exchanges immediate and deferred foreign key declarations with the CLI" {
    if str.len(sys.find_in_path("sqlite3")) > 0 {
        let path = fk_path()
        let _ = sqlite_cli(path, "PRAGMA foreign_keys=ON; CREATE TABLE Child(id INTEGER PRIMARY KEY, k TEXT REFERENCES Parent(code));
            CREATE TABLE Parent(id INTEGER PRIMARY KEY, code TEXT UNIQUE);
            INSERT INTO Parent VALUES(1,'a'); INSERT INTO Child VALUES(1,'a')")
        var db = Sqlite.open(path)
        assert(db.is_valid(), db.last_error())
        db.foreign_keys(true)
        let original = fs.read_bytes(path)
        assert(!db.exec("DELETE FROM Parent") && !db.exec("INSERT INTO Child VALUES(2,'b')"), "SQLite constraints active in Grace")
        assert(fs.read_bytes(path).eq(original), "failed statements never published")
        assert(db.exec("CREATE TABLE New(id INTEGER PRIMARY KEY, pid INT, CONSTRAINT ref FOREIGN KEY(pid) REFERENCES Parent(id) DEFERRABLE INITIALLY DEFERRED);
            BEGIN; INSERT INTO New VALUES(1,2)"), db.last_error())
        assert(!db.commit() && db.in_transaction(), "failed deferred commit")
        assert(db.exec("INSERT INTO Parent VALUES(2,'b'); COMMIT"), db.last_error())
        db.close()
        let result = sqlite_cli(path, "PRAGMA foreign_keys=ON; BEGIN; INSERT INTO New VALUES(2,3); INSERT INTO Parent VALUES(3,'c'); COMMIT;
            PRAGMA integrity_check; PRAGMA foreign_key_check; PRAGMA foreign_key_list(New); SELECT count(*) FROM New")
        assert(result == "ok\n0|0|Parent|pid|id|NO ACTION|NO ACTION|NONE\n2", "CLI verifies Grace references: " + result)
        var again = Sqlite.open(path)
        assert(again.is_valid() && again.query_i64("PRAGMA foreign_keys") == 0, "connection-local switch")
        assert(again.exec("INSERT INTO Child VALUES(4,'missing')"), "disabled switch")
        again.close()
        assert(sqlite_cli(path, "PRAGMA foreign_key_check") == "Child|4|Parent|0", "SQLite sees same orphan")
        assert(fs.remove(path), "remove fixture")
    }
}

test "SQLite cascades primary and unique keys across multiple levels and rewinds them at savepoints" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON;
        CREATE TABLE p(id INTEGER PRIMARY KEY, code TEXT UNIQUE);
        CREATE TABLE c(id INTEGER PRIMARY KEY REFERENCES p ON UPDATE CASCADE ON DELETE CASCADE);
        CREATE TABLE g(id INT REFERENCES c ON UPDATE CASCADE ON DELETE SET NULL);
        CREATE TABLE refs(v TEXT REFERENCES p(code) ON UPDATE CASCADE ON DELETE SET NULL);
        CREATE INDEX by_ref ON refs(v);
        INSERT INTO p VALUES(1,'a'),(2,'b');
        INSERT INTO c VALUES(1),(2); INSERT INTO g VALUES(1),(1),(2);
        INSERT INTO refs VALUES('a'),('b'),(NULL)"), db.last_error())
    let info = db.query("PRAGMA foreign_key_list(refs)")
    assert(info.str(0,5) == "CASCADE" && info.str(0,6) == "SET NULL", "declared actions")
    let before = db.total_changes()
    assert(db.exec("BEGIN; SAVEPOINT s; UPDATE p SET id=11,code='z' WHERE id=1"), db.last_error())
    assert(db.changes() == 1 && db.total_changes() - before == 5, "direct vs cascaded changes")
    assert(db.query_i64("SELECT count(*) FROM c WHERE id=11") == 1 && db.query_i64("SELECT sum(id) FROM g") == 24, "rowid cascade")
    assert(db.query("SELECT v FROM refs WHERE v='z'").len() == 1 && db.query("SELECT v FROM refs WHERE v='a'").len() == 0, "secondary index cascade")
    assert(db.exec("DELETE FROM p WHERE id=11") && db.changes() == 1, "delete cascade")
    assert(db.row_count("c") == 1 && db.query_i64("SELECT count(*) FROM g WHERE id IS NULL") == 2, "grandchild SET NULL")
    assert(db.exec("ROLLBACK TO s; RELEASE s; COMMIT"), db.last_error())
    assert(db.query_i64("SELECT sum(id) FROM g") == 4 && db.query("SELECT id FROM c WHERE id=1").len() == 1, "restored keys")
    assert(db.query("SELECT v FROM refs WHERE v='a'").len() == 1 && db.query_str("PRAGMA integrity_check") == "ok", "restored index")
    assert(db.exec("UPDATE p SET code='x' WHERE id=1") && db.query("SELECT v FROM refs WHERE v='x'").len() == 1, "point update")
    assert(db.exec("INSERT INTO p VALUES(1,'y') ON CONFLICT(id) DO UPDATE SET code=excluded.code"), db.last_error())
    assert(db.query("SELECT v FROM refs WHERE v='y'").len() == 1, "UPSERT action")
    assert(db.exec("INSERT OR REPLACE INTO p VALUES(1,'y')") && db.row_count("c") == 1, "REPLACE triggers DELETE even when same key returns")
    assert(db.query("PRAGMA foreign_key_check").is_empty(), "consistent final state")
}

test "SQLite SET DEFAULT, SET NULL and RESTRICT honor constraints and statement rollback" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON; CREATE TABLE p(id INTEGER PRIMARY KEY);
        CREATE TABLE d(id INTEGER PRIMARY KEY, link INT DEFAULT 0 REFERENCES p ON DELETE SET DEFAULT ON UPDATE SET DEFAULT);
        CREATE TABLE n(link INTEGER NOT NULL REFERENCES p ON UPDATE SET NULL);
        INSERT INTO p VALUES(1),(2); INSERT INTO d VALUES(1,1),(2,2)"), db.last_error())
    assert(!db.exec("DELETE FROM p WHERE id=1") && db.last_code() == sqlite.SQLITE_CONSTRAINT, "default must reference a parent")
    assert(db.query_i64("SELECT link FROM d WHERE id=1") == 1 && db.row_count("p") == 2, "failed default rolled back")
    assert(db.exec("INSERT INTO p VALUES(0); DELETE FROM p WHERE id=1; UPDATE p SET id=3 WHERE id=2"), db.last_error())
    assert(db.query_i64("SELECT sum(link) FROM d") == 0, "default on update and delete")
    assert(db.exec("INSERT INTO n VALUES(3)"), db.last_error())
    assert(!db.exec("UPDATE OR IGNORE p SET id=5 WHERE id=3"), "SET NULL cannot violate NOT NULL")
    assert(db.query_i64("SELECT link FROM n") == 3 && db.query_i64("SELECT count(*) FROM p WHERE id=3") == 1, "parent update restored")
    assert(db.exec("CREATE TABLE r(link INT REFERENCES p ON DELETE RESTRICT ON UPDATE RESTRICT DEFERRABLE INITIALLY DEFERRED);
        INSERT INTO r VALUES(3); BEGIN"), db.last_error())
    assert(!db.exec("DELETE FROM p WHERE id=3"), "RESTRICT is immediate even on a deferred foreign key")
    assert(!db.exec("INSERT OR REPLACE INTO p VALUES(3)"), "RESTRICT sees transient delete")
    assert(db.exec("DELETE FROM n; PRAGMA defer_foreign_keys=ON; DELETE FROM p WHERE id=3"), db.last_error())
    assert(!db.commit() && db.exec("INSERT INTO p VALUES(3); COMMIT"), "connection-level deferral permits repair")
}

test "SQLite cyclic and self-referential cascades terminate and RETURNING counts direct mutations" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON;
        CREATE TABLE tree(id INTEGER PRIMARY KEY, prev INT REFERENCES tree ON DELETE CASCADE ON UPDATE CASCADE);
        INSERT INTO tree VALUES(1,1),(2,1),(3,2),(4,3); UPDATE tree SET id=9 WHERE id=1"), db.last_error())
    assert(db.query_i64("SELECT count(*) FROM tree WHERE prev=9") == 2, "self and dependent update")
    assert(db.exec("BEGIN"), db.last_error())
    let removed = db.query("DELETE FROM tree RETURNING id")
    assert(removed.len() == 1 && removed.i64(0,0) == 9 && db.changes() == 1 && db.row_count("tree") == 0, "descendants excluded from RETURNING")
    assert(db.rollback() && db.row_count("tree") == 4, "rollback restores entire tree")
    assert(db.exec("CREATE TABLE a(id INTEGER PRIMARY KEY REFERENCES b ON UPDATE CASCADE ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED);
        CREATE TABLE b(id INTEGER PRIMARY KEY REFERENCES a ON UPDATE CASCADE ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED);
        BEGIN; INSERT INTO a VALUES(1); INSERT INTO b VALUES(1); COMMIT; UPDATE a SET id=5"), db.last_error())
    assert(db.query_i64("SELECT id FROM b") == 5 && db.query("PRAGMA foreign_key_check").is_empty(), "cycle reaches stable keys")
    assert(db.exec("DELETE FROM b") && db.row_count("a") == 0 && db.row_count("b") == 0, "cycle deletion")
    assert(db.query_str("PRAGMA integrity_check") == "ok", "cycle integrity")
}

test "SQLite cascades enforce child CHECK, unique and grandchild restrictions atomically" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON; CREATE TABLE p(id INTEGER PRIMARY KEY);
        CREATE TABLE child(id INTEGER PRIMARY KEY, link INT UNIQUE CHECK(link<10) REFERENCES p ON UPDATE CASCADE ON DELETE CASCADE);
        CREATE TABLE guard(x REFERENCES child ON DELETE RESTRICT);
        INSERT INTO p VALUES(1),(2); INSERT INTO child VALUES(11,1),(12,2); INSERT INTO guard VALUES(12)"), db.last_error())
    assert(!db.exec("UPDATE p SET id=id+8"), "later child CHECK fails")
    assert(db.query_i64("SELECT sum(id) FROM p") == 3 && db.query_i64("SELECT sum(link) FROM child") == 3, "updates undone")
    assert(!db.exec("DELETE FROM p"), "grandchild blocks second deletion")
    assert(db.row_count("p") == 2 && db.row_count("child") == 2 && db.row_count("guard") == 1, "deletions undone")
    assert(!db.exec("DROP TABLE p") && db.has_table("p"), "implicit drop deletion guarded")
    assert(db.exec("CREATE TABLE defaults(link INT UNIQUE DEFAULT 2 REFERENCES p ON DELETE SET DEFAULT); INSERT INTO defaults VALUES(1),(2)"), db.last_error())
    assert(!db.exec("DELETE FROM p WHERE id=1"), "SET DEFAULT violates UNIQUE")
    assert(db.exec("DELETE FROM defaults; DELETE FROM guard; BEGIN; DROP TABLE p"), db.last_error())
    assert(db.row_count("child") == 0 && !db.has_table("p"), "DROP triggers implicit cascade")
    assert(db.rollback() && db.row_count("child") == 2 && db.row_count("p") == 2, "DROP rollback")
    assert(db.query("PRAGMA foreign_key_check").is_empty() && db.query_str("PRAGMA integrity_check") == "ok", "indexes consistent")
}

test "SQLite CLI and Grace agree on referential actions and preserve them through rewrites" {
    if str.len(sys.find_in_path("sqlite3")) > 0 {
        let path = fk_path()
        let oracle = fk_path()
        let schema = "PRAGMA foreign_keys=ON; CREATE TABLE p(id INTEGER PRIMARY KEY, name TEXT UNIQUE);
            CREATE TABLE c(id INTEGER PRIMARY KEY, parent INT REFERENCES p ON UPDATE CASCADE ON DELETE CASCADE, name TEXT REFERENCES p(name) ON DELETE SET NULL ON UPDATE CASCADE);
            CREATE TABLE g(k INTEGER DEFAULT 0 REFERENCES p ON UPDATE SET DEFAULT ON DELETE SET DEFAULT);
            INSERT INTO p VALUES(0,'zero'),(1,'one'),(2,'two'); INSERT INTO c VALUES(11,1,'two'),(12,2,'one');
            INSERT INTO g VALUES(1),(2)"
        let writes = "PRAGMA foreign_keys=ON; UPDATE p SET id=7,name='seven' WHERE id=1; DELETE FROM p WHERE id=2"
        let report = "PRAGMA integrity_check; PRAGMA foreign_key_check; PRAGMA foreign_key_list(c);
            SELECT id,parent,name FROM c ORDER BY id; SELECT count(*),sum(k) FROM g; SELECT id,name FROM p ORDER BY id"
        let _ = sqlite_cli(path, schema)
        let expected = sqlite_cli(oracle, schema + "; " + writes + "; " + report)
        var db = Sqlite.open(path)
        assert(db.is_valid() && db.exec(writes), db.last_error())
        assert(db.exec("CREATE TABLE extra(k INT REFERENCES p ON DELETE SET NULL ON UPDATE CASCADE); INSERT INTO extra VALUES(7)"), db.last_error())
        db.close()
        let actual = sqlite_cli(path, report)
        assert(actual == expected, "CLI differential: " + actual)
        let verified = sqlite_cli(path, "PRAGMA foreign_keys=ON; UPDATE p SET id=8 WHERE id=7; SELECT k FROM extra; DELETE FROM p WHERE id=8; SELECT k IS NULL FROM extra; PRAGMA integrity_check; PRAGMA foreign_key_check")
        assert(verified == "8\n1\nok", "SQLite enforces Grace actions: " + verified)
        assert(fs.remove(path) && fs.remove(oracle), "remove fixtures")
    }
}

test "SQLite rolls back a cascade beyond the depth limit and permits a subsequent shorter one" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON; CREATE TABLE chain(id INTEGER PRIMARY KEY, link INT REFERENCES chain ON DELETE CASCADE);
        BEGIN; INSERT INTO chain VALUES(1,NULL)"), db.last_error())
    var ins = db.prepare("INSERT INTO chain VALUES(?,?)")
    var id: i64 = 2
    while id <= 1002 {
        assert(ins.reset().arg_i64(id).arg_i64(id - 1).exec() == 1, db.last_error())
        id += 1
    }
    assert(db.commit(), db.last_error())
    assert(!db.exec("DELETE FROM chain WHERE id=1") && str.contains(db.last_error(), "recursion"), "depth limit")
    assert(db.row_count("chain") == 1002 && db.query("PRAGMA foreign_key_check").is_empty(), "all descendants restored")
    assert(db.exec("DELETE FROM chain WHERE id=2") && db.row_count("chain") == 1, "depth state reset")
}

test "SQLite UPDATE OR REPLACE skips a row deleted by its own cascade" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON;
        CREATE TABLE t(id INTEGER PRIMARY KEY, code TEXT UNIQUE, owner INTEGER REFERENCES t ON DELETE CASCADE);
        INSERT INTO t VALUES(1,'a',NULL),(2,'b',1); BEGIN"), db.last_error())
    let before = db.total_changes()
    assert(db.exec("UPDATE OR REPLACE t SET id=1 WHERE id=2"), db.last_error())
    assert(db.changes() == 0 && db.total_changes() - before == 1 && db.row_count("t") == 0, "rowid target removed by cascade")
    assert(db.rollback() && db.query_i64("SELECT id FROM t WHERE code='b'") == 2, "rollback restores both rows and index")
    assert(db.exec("UPDATE OR REPLACE t SET code='a' WHERE id=2") && db.changes() == 0, "point update target removed by cascade")
    assert(db.row_count("t") == 0 && db.exec("INSERT INTO t VALUES(1,'a',NULL),(2,'b',1)"), "no stale keys")
    assert(db.query_str("PRAGMA integrity_check") == "ok", db.last_error())
}

test "SQLite indexed foreign key actions filter stale index entries and preserve cross-affinity matches" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON; CREATE TABLE p(id INTEGER PRIMARY KEY);
        CREATE TABLE c(id INTEGER PRIMARY KEY, parent INTEGER REFERENCES p ON UPDATE CASCADE ON DELETE CASCADE);
        CREATE INDEX by_parent ON c(parent);
        CREATE TABLE other(parent TEXT REFERENCES p ON UPDATE CASCADE ON DELETE CASCADE);
        CREATE INDEX other_parent ON other(parent);
        INSERT INTO p VALUES(1),(2); INSERT INTO c VALUES(1,'001'),(2,1),(3,2);
        INSERT INTO other VALUES('001'); UPDATE c SET parent=2 WHERE id=1; BEGIN;
        UPDATE p SET id=7 WHERE id=1; ROLLBACK; UPDATE p SET id=9 WHERE id=1"), db.last_error())
    assert(db.query_i64("SELECT count(*) FROM c WHERE parent=9") == 1 && db.query_i64("SELECT sum(parent) FROM c") == 13, "live index entries only")
    assert(db.query_str("SELECT parent FROM other") == "9", "parent affinity overrides incompatible index representation")
    assert(db.exec("DELETE FROM p WHERE id=2") && db.row_count("c") == 1 && db.row_count("other") == 1, "indexed cascade")
    assert(db.query_str("PRAGMA integrity_check") == "ok" && db.query("PRAGMA foreign_key_check").is_empty(), "valid indexed references")
}
