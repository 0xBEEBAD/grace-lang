use std.sqlite.{Sqlite,SQLITE_CONSTRAINT}
use std.fs
use std.sys
use std.str

test "foreign keys use full declared tuples, parent affinity and matching permutations" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON;
        CREATE TABLE p(a INTEGER,b TEXT, PRIMARY KEY(b DESC,a));
        CREATE TABLE c(x TEXT,y INTEGER, FOREIGN KEY(x,y) REFERENCES p(a,b) MATCH FULL);
        INSERT INTO p VALUES(1,'2'),(1,'3'),(2,'4');
        INSERT INTO c VALUES('001',2),(NULL,5),('5',NULL)"),db.last_error())
    assert !db.exec("INSERT INTO c VALUES('001',4)") && db.last_code() == SQLITE_CONSTRAINT
    assert !db.exec("UPDATE c SET y=4 WHERE x='001'")
    assert !db.exec("UPDATE p SET b='9' WHERE a=1 AND b='2'")
    assert db.exec("UPDATE p SET b='9' WHERE a=1 AND b='3'")
    assert db.exec("INSERT OR REPLACE INTO p VALUES(1,'2')")
    assert !db.exec("DELETE FROM p WHERE a=1")
    assert db.query_i64("SELECT count(*) FROM p") == 3
    let meta = db.query("PRAGMA foreign_key_list(c)")
    assert meta.len() == 2 && meta.i64(1,0) == 0 && meta.i64(1,1) == 1
    assert meta.str(0,3) == "x" && meta.str(0,4) == "a" && meta.str(1,4) == "b" && meta.str(0,7) == "NONE"
    assert db.query("PRAGMA foreign_key_check").len() == 0
    assert !db.exec("DROP TABLE p") && db.has_table("p")
    assert db.exec("DELETE FROM c; DROP TABLE p")
}

test "composite implicit references are deferred and repairable across savepoints and renames" {
    var db = Sqlite.open_memory()
    assert db.exec("PRAGMA foreign_keys=ON;
        CREATE TABLE p(a,b,PRIMARY KEY(b,a));
        CREATE TABLE c(x,y,FOREIGN KEY(x,y) REFERENCES p DEFERRABLE INITIALLY DEFERRED);
        BEGIN; INSERT INTO c VALUES('b',1),('a',2)")
    assert !db.commit() && db.in_transaction()
    assert db.exec("SAVEPOINT one; INSERT INTO p VALUES(1,'b'); ROLLBACK TO one; RELEASE one")
    assert !db.commit()
    assert db.exec("ALTER TABLE p RENAME TO parents; INSERT INTO parents VALUES(1,'b'),(2,'a')")
    assert(db.commit(),db.last_error())
    assert db.exec("BEGIN; DELETE FROM parents")
    assert !db.commit() && db.query("PRAGMA foreign_key_check").len() == 2
    assert db.exec("UPDATE c SET y=NULL; COMMIT")
    assert db.query("PRAGMA foreign_key_check").len() == 0
}

test "composite check flags only new violations and detects invalid parent definitions" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE p(a,b); CREATE UNIQUE INDEX u ON p(a,b);
        CREATE TABLE c(x,y,FOREIGN KEY(x,y) REFERENCES p(a,b));
        INSERT INTO p VALUES(1,2),(1,3); INSERT INTO c VALUES(1,2),(1,4); PRAGMA foreign_keys=ON")
    assert db.exec("DELETE FROM p WHERE b=3")
    assert !db.exec("DELETE FROM p WHERE b=2")
    let broken = db.query("PRAGMA foreign_key_check")
    assert broken.len() == 1 && broken.i64(0,1) == 2
    assert db.exec("DROP INDEX u")
    assert !db.exec("INSERT INTO c VALUES(1,2)") && str.contains(db.last_error(),"mismatch")
    assert db.exec("CREATE UNIQUE INDEX v ON p(b,a)")
    assert db.exec("INSERT INTO c VALUES(1,2)")
}

test "CLI reads composite foreign keys and constraints after dependency rewrites" {
    if sys.find_in_path("sqlite3") == "" { return }
    let dir = fs.make_temp_dir("composite-fk-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir,"db")
    var db = Sqlite.open(path)
    assert db.exec("PRAGMA foreign_keys=ON; CREATE TABLE p(a TEXT,b INT,UNIQUE(b,a));
        CREATE TABLE c(x TEXT,y INT, FOREIGN KEY(x,y) REFERENCES p(a,b) MATCH SIMPLE);
        INSERT INTO p VALUES('first',2); INSERT INTO c VALUES('first',2);
        ALTER TABLE p RENAME COLUMN b TO n; ALTER TABLE c RENAME COLUMN x TO label")
    db.close()
    var args = StrVec.new()
    args.push(sys.find_in_path("sqlite3")); args.push(path)
    args.push("PRAGMA foreign_keys=ON; PRAGMA integrity_check; PRAGMA foreign_key_check; INSERT INTO c VALUES('first',2); SELECT label,y FROM c LIMIT 1")
    assert sys.exec_capture(args) == 0 && str.trim(sys.last_stdout()) == "ok\nfirst|2"
    var again = Sqlite.open(path)
    assert again.is_valid() && again.row_count("c") == 2
    assert again.exec("PRAGMA foreign_keys=ON") && !again.exec("UPDATE c SET y=3")
    again.close()
}
