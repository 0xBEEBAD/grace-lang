use std.fs
use std.sqlite
use std.sqlite.{Sqlite}
use std.str
use std.sys

fn rename_cli(path: str, sql: str) -> str {
    var args = StrVec.new()
    args.push(sys.find_in_path("sqlite3"))
    args.push(path)
    args.push(sql)
    let status = sys.exec_capture(args)
    assert(status == 0, sys.last_stderr())
    str.trim(sys.last_stdout())
}

test "SQLite RENAME changes only bound identifiers and maintains constraints and autoindexes" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON;
        CREATE TABLE Items(id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT DEFAULT 'code',
            CHECK(length(code)>0 AND code<>'invalid'), UNIQUE(code)) STRICT;
        CREATE INDEX code_idx ON items(code);
        CREATE TABLE orders(item_id INT, code TEXT, FOREIGN KEY(item_id) REFERENCES Items(id) ON UPDATE CASCADE);
        CREATE TABLE history(code TEXT, item INT);
        CREATE TRIGGER changed AFTER UPDATE OF code,id ON items WHEN OLD.code IS NOT NEW.code BEGIN
            INSERT INTO history(code,item) VALUES(NEW.code, NEW.id);
        END;
        CREATE VIEW summary AS SELECT items.code AS label, o.code AS other_code, 'code' AS literal
            FROM items JOIN orders o ON items.id=o.item_id;
        INSERT INTO items VALUES(5,'old'); INSERT INTO orders VALUES(5,'unrelated')"), db.last_error())
    assert(db.exec("ALTER TABLE items RENAME COLUMN code TO label; ALTER TABLE items RENAME id TO item_key;
        ALTER TABLE Orders RENAME COLUMN item_id TO ref; ALTER TABLE items RENAME TO Products"), db.last_error())
    assert(!db.has_table("items") && db.has_table("products"), "table lookup")
    assert(db.exec("UPDATE products SET label='new', item_key=6 WHERE item_key=5"), db.last_error())
    assert(db.query_i64("SELECT ref FROM orders") == 6, "rebound foreign key action")
    assert(db.query_str("SELECT code FROM history") == "new" && db.query_i64("SELECT item FROM history") == 6, "trigger event, OLD and NEW")
    let row = db.query("SELECT * FROM summary")
    assert(row.len() == 1 && row.str(0,0) == "new" && row.str(0,1) == "unrelated" && row.str(0,2) == "code", "view preserves aliases and unrelated columns")
    assert(db.query_i64("SELECT count(*) FROM sqlite_schema WHERE name='sqlite_autoindex_Products_1'") == 1, "renamed autoindex")
    assert(db.query_str("SELECT tbl_name FROM sqlite_schema WHERE name='code_idx'") == "Products", "explicit index retains name")
    assert(!db.exec("INSERT INTO products(label) VALUES('new')") && !db.exec("INSERT INTO products(label) VALUES('invalid')"), "CHECK and UNIQUE active")
    assert(db.exec("INSERT INTO products DEFAULT VALUES") && db.last_insert_rowid() == 7, "automatic key continues")
    assert(db.query_str("SELECT name FROM sqlite_sequence") == "Products" && db.query_str("SELECT label FROM Products WHERE item_key=7") == "code", "sequence and string default")
    var loaded = Sqlite.from_bytes(db.to_bytes())
    assert(loaded.is_valid(), loaded.last_error())
    loaded.foreign_keys(true)
    assert(!loaded.exec("DELETE FROM Products WHERE item_key=6") && loaded.exec("UPDATE products SET label='again' WHERE item_key=6"), loaded.last_error())
    assert(loaded.row_count("history") == 2 && loaded.query_str("PRAGMA integrity_check") == "ok", "reopen rewritten constraints and triggers")
}

test "SQLite RENAME guards against collisions and invalid dependent views atomically" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY,x INT UNIQUE); CREATE TABLE other(k INT,y INT);
        CREATE INDEX named_index ON t(x); INSERT INTO t VALUES(1,8); INSERT INTO other VALUES(1,9);
        CREATE VIEW ambiguous AS SELECT x FROM t JOIN other ON t.id=other.k"), db.last_error())
    let cookie = db.query_i64("PRAGMA schema_version")
    assert(!db.exec("ALTER TABLE t RENAME COLUMN x TO y") && str.contains(db.last_error(), "ambiguous"), "ambiguous view rejected")
    assert(db.query_i64("SELECT x FROM ambiguous") == 8 && db.query_i64("PRAGMA schema_version") == cookie, "old schema still active")
    assert(!db.exec("ALTER TABLE t RENAME TO other") && !db.exec("ALTER TABLE t RENAME TO ambiguous"), "object collision")
    assert(!db.exec("ALTER TABLE t RENAME TO named_index") && !db.exec("ALTER TABLE t RENAME TO sqlite_internal"), "index collision and reserved names")
    assert(!db.exec("ALTER TABLE t RENAME COLUMN absent TO y") && !db.exec("ALTER TABLE t RENAME x TO id"), "unknown or duplicate column")
    assert(db.exec("DROP VIEW ambiguous; CREATE VIEW first AS SELECT x FROM t; CREATE VIEW second AS SELECT x FROM first"), db.last_error())
    assert(!db.exec("ALTER TABLE t RENAME x TO z") && db.query_i64("SELECT x FROM second") == 8, "dependent view still needs old output")
    assert(db.exec("DROP VIEW second; ALTER TABLE t RENAME x TO z") && db.query_i64("SELECT z FROM first") == 8, "retry after resolving dependency")
    assert(db.query_str("PRAGMA integrity_check") == "ok", "no stale index names")
}

test "SQLite RENAME handles correlated SELECTs, aliases, independent CTE scopes and external trigger writes" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, x INT); CREATE TABLE inc(id INT, x INT);
        INSERT INTO t VALUES(1,2);
        CREATE VIEW same_alias AS SELECT t.x AS x FROM t AS t;
        CREATE VIEW indirect AS SELECT t.*, (SELECT count(*) FROM inc i WHERE i.id=t.id AND i.x<t.x) AS n FROM t;
        CREATE VIEW shadowed AS WITH t(x) AS (SELECT 55) SELECT x FROM t;
        CREATE TRIGGER add_delta AFTER INSERT ON inc BEGIN UPDATE t SET x=x+NEW.x WHERE t.id=NEW.id; END"), db.last_error())
    assert(db.exec("ALTER TABLE t RENAME TO numbers; ALTER TABLE numbers RENAME x TO amount; INSERT INTO inc VALUES(1,5)"), db.last_error())
    assert(db.query_i64("SELECT x FROM same_alias") == 7, "explicit alias retained")
    assert(db.query_i64("SELECT x FROM shadowed") == 55, "CTE shadows renamed table")
    let row = db.query("SELECT * FROM indirect")
    assert(row.len() == 1 && row.col_name(1) == "amount" && row.i64(0,1) == 7 && row.i64(0,2) == 1, "star and correlated references")
    assert(db.exec("CREATE VIEW capture AS WITH conflicts AS (SELECT 88 AS amount) SELECT amount FROM numbers"), db.last_error())
    assert(!db.exec("ALTER TABLE numbers RENAME TO conflicts") && db.query_i64("SELECT amount FROM capture") == 7, "prevent CTE capture")
}

test "SQLite RENAME is reversible across savepoints, key repairs, later DDL and cached plans" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys=ON; CREATE TABLE parent(id INTEGER PRIMARY KEY AUTOINCREMENT, x TEXT UNIQUE CHECK(length(x)>0));
        CREATE TABLE child(ref INT REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED);
        CREATE TABLE audit(v TEXT); CREATE TRIGGER track AFTER INSERT ON parent BEGIN INSERT INTO audit VALUES(NEW.x); END;
        CREATE VIEW labels AS SELECT x FROM parent; INSERT INTO parent VALUES(5,'a')"), db.last_error())
    let original = db.query_json("SELECT type,name,tbl_name,sql FROM sqlite_schema ORDER BY name")
    var prepared = db.prepare("SELECT x FROM parent WHERE id=?")
    assert(prepared.arg_i64(5).query_str() == "a", "prepared statement")
    assert(db.exec("BEGIN; SAVEPOINT s; ALTER TABLE parent RENAME COLUMN x TO renamed; ALTER TABLE parent RENAME TO temp;
        ALTER TABLE temp ADD COLUMN more INT DEFAULT 1; INSERT INTO temp(renamed) VALUES('b');
        CREATE TABLE parent(reused); ROLLBACK TO s; RELEASE s; COMMIT"), db.last_error())
    assert(db.query_json("SELECT type,name,tbl_name,sql FROM sqlite_schema ORDER BY name") == original, "exact definition rollback")
    assert(!db.has_table("temp") && prepared.reset().arg_i64(5).query_str() == "a", "cached plan restored")
    assert(db.row_count("audit") == 1 && db.query_i64("SELECT seq FROM sqlite_sequence WHERE name='parent'") == 5, "side effects rewound")
    assert(db.exec("BEGIN; INSERT INTO child VALUES(8); ALTER TABLE parent RENAME TO p;
        ALTER TABLE p RENAME COLUMN id TO pid; INSERT INTO p VALUES(8,'fixed'); COMMIT"), db.last_error())
    assert(db.query("PRAGMA foreign_key_check").is_empty(), "pending key follows renamed parent")
    assert(!db.exec("ALTER TABLE sqlite_sequence RENAME TO seq") && !db.exec("ALTER TABLE sqlite_sequence RENAME seq TO value"), "protected sequence table")
    assert(db.query_str("SELECT x FROM labels WHERE x='fixed'") == "fixed", "view rebound")
}

test "SQLite CLI exchanges renamed schemas with quoted names and automatic keys" {
    if sys.find_in_path("sqlite3") == "" { return }
    let dir = fs.make_temp_dir("grace-rename-")
    assert dir != ""
    defer { assert fs.remove_all(dir) }
    let path = fs.path_join(dir,"rename.db")
    let _ = rename_cli(path, "CREATE TABLE src(id INTEGER PRIMARY KEY AUTOINCREMENT, value TEXT UNIQUE CHECK(length(value)>0));
        CREATE TABLE log(k INT REFERENCES src(id), value TEXT);
        CREATE TRIGGER save AFTER INSERT ON src BEGIN INSERT INTO log(k,value) VALUES(NEW.id,NEW.value); END;
        CREATE INDEX lookup ON src(value); CREATE VIEW readable AS SELECT src.value AS val FROM src;
        INSERT INTO src(value) VALUES('old')")
    var db = Sqlite.open(path)
    assert(db.is_valid(), db.last_error())
    assert(db.exec("ALTER TABLE src RENAME COLUMN value TO \"unit \"\"price\"\"\";
        ALTER TABLE src RENAME TO \"new table\"; INSERT INTO \"new table\"(\"unit \"\"price\"\"\") VALUES('Grace')"), db.last_error())
    db.close()
    // Apple ships a CLI with legacy renames enabled. Ask SQLite to update
    // dependent views and foreign keys when it renames the table back.
    let result = rename_cli(path, "PRAGMA legacy_alter_table=OFF; PRAGMA integrity_check; PRAGMA foreign_key_check;
        INSERT INTO \"new table\"(\"unit \"\"price\"\"\") VALUES('CLI'); SELECT val FROM readable ORDER BY val;
        SELECT k,value FROM log ORDER BY k; SELECT name,seq FROM sqlite_sequence;
        ALTER TABLE \"new table\" RENAME TO final; ALTER TABLE final RENAME COLUMN \"unit \"\"price\"\"\" TO title")
    assert(result == "ok\nCLI\nGrace\nold\n1|old\n2|Grace\n3|CLI\nnew table|3", "CLI verifies rewritten file: " + result)
    var again = Sqlite.open(path)
    assert(again.is_valid() && again.exec("INSERT INTO final(title) VALUES('more')"), again.last_error())
    assert(again.last_insert_rowid() == 4 && again.query_str("SELECT value FROM log WHERE k=4") == "more", "reload CLI rename")
    again.close()
    assert(rename_cli(path, "PRAGMA integrity_check; PRAGMA foreign_key_check") == "ok", "final database")
}

test "SQLite RENAME rebinds compound ordering, unused CTEs and quoted keywords" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(x INT); INSERT INTO t VALUES(2),(1);
        CREATE VIEW both AS SELECT x FROM t UNION ALL SELECT x FROM t ORDER BY x;
        CREATE VIEW unused AS WITH ignored AS (SELECT x FROM t) SELECT 1;
        ALTER TABLE t RENAME COLUMN x TO \"current_timestamp\""), db.last_error())
    let both = db.query("SELECT * FROM both")
    assert(both.len() == 4 && both.i64(0,0) == 1 && both.i64(3,0) == 2, "ORDER BY must reference renamed output")
    let sql = db.query_str("SELECT sql FROM sqlite_schema WHERE name='unused'")
    assert(str.contains(sql, "current_timestamp") && db.query_i64("SELECT * FROM unused") == 1, "unused CTE rewritten")
    assert(db.exec("CREATE VIEW editable AS SELECT \"current_timestamp\" FROM t;
        CREATE TRIGGER write_back INSTEAD OF UPDATE ON editable BEGIN UPDATE t SET \"current_timestamp\"=NEW.\"current_timestamp\"; END"), db.last_error())
    assert(!db.exec("ALTER TABLE t RENAME COLUMN \"current_timestamp\" TO y"), "do not leave an invalid NEW column on a dependent view")
    assert(db.exec("UPDATE editable SET \"current_timestamp\"=9") && db.query_i64("SELECT sum(\"current_timestamp\") FROM t") == 18, "failed rename fully undone")
}
